import Foundation
import ImageIO
import UniformTypeIdentifiers

public typealias ClipboardExportFormat = FinderClipboardFormat

public enum ClipboardExportError: LocalizedError, Equatable {
    case incompatible, invalidJSON, invalidLink, invalidImage, webPDimensions, invalidExtension

    public var errorDescription: String? {
        switch self {
        case .incompatible: "剪贴板内容与所选格式不符，请重新选择。"
        case .invalidJSON: "无法解析 JSON，请检查内容或改用 TXT 保存。"
        case .invalidLink: "请复制完整的 HTTP 或 HTTPS 网址。"
        case .invalidImage: "无法处理这张图片，请检查图片格式和尺寸。"
        case .webPDimensions: "WebP 的宽高不能超过 16,383 像素，请选择 PNG 或 JPEG。"
        case .invalidExtension: "请输入扩展名，只能包含字母、数字、短横线和下划线。"
        }
    }
}

/// Export uses a snapshot taken when the user invokes the action. Never re-read
/// the system clipboard after the user has reviewed the preview.
public enum ClipboardExport {
    public static func formats(for content: ClipboardContent) -> [ClipboardExportFormat] {
        switch content {
        case .image: return [.png, .jpg, .webp]
        case .text(let text):
            var formats: [ClipboardExportFormat] = [.txt, .md, .json, .html, .csv]
            if webURL(text) != nil { formats.append(.webloc) }
            return formats + [.custom]
        case .files: return [.files]
        }
    }

    public static func resolveFormat(
        for content: ClipboardContent, requested: String?
    ) throws -> ClipboardExportFormat {
        let available = formats(for: content)
        guard let requested else { return available[0] }
        guard let format = ClipboardExportFormat(rawValue: requested), available.contains(format) else {
            if requested == "webloc", case .text = content { throw ClipboardExportError.invalidLink }
            throw ClipboardExportError.incompatible
        }
        return format
    }

    @discardableResult
    public static func save(
        _ content: ClipboardContent, in directory: URL, name: String,
        format: ClipboardExportFormat, customExtension: String = ""
    ) throws -> URL {
        let stem = try FinderFileOperations.validateNewFileName(name)
        let ext: String
        if format == .custom {
            let value = customExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            ext = value.hasPrefix(".") ? String(value.dropFirst()) : value
            guard !ext.isEmpty, ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-".contains($0)) }) else {
                throw ClipboardExportError.invalidExtension
            }
        } else {
            ext = format.rawValue
        }
        let suffix = "." + ext
        let filename = try FinderFileOperations.validateNewFileName(
            stem.lowercased().hasSuffix(suffix.lowercased()) ? stem : stem + suffix
        )
        guard directory.isFileURL, directory.host()?.isEmpty != false,
              try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw FinderFileOperationError.directoryNotFound(directory.path)
        }
        let target = directory.standardizedFileURL.appendingPathComponent(filename, isDirectory: false)
        guard target.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path else {
            throw FinderFileOperationError.invalidFileName("目标路径超出选定目录。")
        }
        let data = try encode(content, format: format)
        do {
            // Exclusive creation also rejects a conflicting symlink or a file created
            // between confirmation and the end of a large image conversion.
            try data.write(to: target, options: .withoutOverwriting)
        } catch CocoaError.fileWriteFileExists {
            throw FinderFileOperationError.fileAlreadyExists(filename)
        }
        return target
    }

    static func encode(_ content: ClipboardContent, format: ClipboardExportFormat) throws -> Data {
        switch content {
        case .text(let text):
            switch format {
            case .txt, .md, .html, .custom:
                return Data(text.utf8)
            case .json:
                do {
                    let object = try JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed)
                    return try JSONSerialization.data(withJSONObject: object, options: [
                        .prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed
                    ])
                } catch {
                    throw ClipboardExportError.invalidJSON
                }
            case .csv:
                // Spreadsheet selections usually carry tab-separated plain text.
                // Already comma-separated input is kept byte for byte.
                guard text.contains("\t") else { return Data(text.utf8) }
                let csv = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { line in
                    line.split(separator: "\t", omittingEmptySubsequences: false).map { field in
                        "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                    }.joined(separator: ",")
                }.joined(separator: "\r\n")
                return Data(csv.utf8)
            case .webloc:
                guard let url = webURL(text) else { throw ClipboardExportError.invalidLink }
                return try PropertyListSerialization.data(
                    fromPropertyList: ["URL": url.absoluteString], format: .xml, options: 0
                )
            default: throw ClipboardExportError.incompatible
            }
        case .image(let data, _, _, _):
            return try encodeImage(data, format: format)
        case .files:
            // File references must go through the copy preview, never become path text.
            throw ClipboardExportError.incompatible
        }
    }

    private static func webURL(_ text: String) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.contains(where: \.isWhitespace), let url = URL(string: value),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static let canEncodeWebP = (CGImageDestinationCopyTypeIdentifiers() as? [String])?
        .contains(UTType.webP.identifier) == true

    /// A native encoder may compress the image. The literal-only fallback has
    /// a predictable size, which can be useful before saving a large capture.
    public static func estimatedWebPBytes(for content: ClipboardContent) -> Int? {
        guard !canEncodeWebP, case let .image(_, type, width, height) = content,
              type != UTType.webP.identifier, ClipboardExportWebP.validDimensions.contains(width),
              ClipboardExportWebP.validDimensions.contains(height) else { return nil }
        return ClipboardExportWebP.fileSize(width: width, height: height)
    }

    private static func encodeImage(_ data: Data, format: ClipboardExportFormat) throws -> Data {
        let type: UTType
        switch format {
        case .png: type = .png
        case .jpg: type = .jpeg
        case .webp: type = .webP
        default: throw ClipboardExportError.incompatible
        }

        guard data.count <= ClipboardContent.maxImageBytes,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= ClipboardContent.maxPixels / height else {
            throw ClipboardExportError.invalidImage
        }
        if CGImageSourceGetType(source) as String? == type.identifier,
           CGImageSourceGetStatus(source) == .statusComplete { return data }

        // Apply EXIF orientation while decoding at the original resolution.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height)
        ]
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        guard let image = orientation == 1 ? CGImageSourceCreateImageAtIndex(source, 0, nil)
                : CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ClipboardExportError.invalidImage
        }
        if format == .webp && !canEncodeWebP { return try ClipboardExportWebP.encode(image) }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil)
        else { throw ClipboardExportError.invalidImage }
        let settings: [CFString: Any] = format == .jpg ? [
            kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImageDestinationBackgroundColor: CGColor(gray: 1, alpha: 1)
        ] : [:]
        CGImageDestinationAddImage(destination, image, settings as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw ClipboardExportError.invalidImage }
        return output as Data
    }
}
