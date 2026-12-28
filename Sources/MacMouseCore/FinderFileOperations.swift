import Darwin
import Foundation

public enum NewFileTemplate: String, CaseIterable, Codable, Sendable, Identifiable {
    case markdown = "md"
    case plainText = "txt"
    case json = "json"
    case csv = "csv"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .markdown: return "Markdown"
        case .plainText: return "纯文本"
        case .json: return "JSON"
        case .csv: return "CSV"
        }
    }

    public var fileExtension: String { rawValue }

    public var defaultContent: String {
        switch self {
        case .markdown: return "# 标题\n\n"
        case .plainText: return ""
        case .json: return "{\n  \n}\n"
        case .csv: return "名称,备注\n"
        }
    }
}

public enum FinderFileOperationError: Error, LocalizedError, Equatable {
    case invalidFileName(String)
    case directoryNotFound(String)
    case fileAlreadyExists(String)
    case writeFailed(String)
    case unreadableContent(String)
    case fileTooLarge(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidFileName(let reason): return reason
        case .directoryNotFound(let path): return "目标目录不存在：\(path)"
        case .fileAlreadyExists(let name): return "文件「\(name)」已存在，已阻止覆盖。"
        case .writeFailed(let detail): return "创建文件失败：\(detail)"
        case .unreadableContent(let detail): return "无法读取文本内容：\(detail)"
        case .fileTooLarge(let limit): return "文件超过 \(limit / 1024) KB 上限，已跳过复制内容。"
        }
    }
}

public enum FinderFileOperations {
    public static func stem(of fileName: String) -> String {
        if fileName.hasPrefix(".") && !fileName.dropFirst().contains(".") {
            return fileName
        }
        guard let dotIndex = fileName.lastIndex(of: "."), dotIndex != fileName.startIndex else {
            return fileName
        }
        return String(fileName[..<dotIndex])
    }

    public static func extensionSuffix(of fileName: String) -> String {
        let base = stem(of: fileName)
        return String(fileName.dropFirst(base.count))
    }

    public static func formatPaths(_ urls: [URL]) -> String {
        urls.map(\.path).joined(separator: "\n")
    }

    public static func formatFileNames(_ urls: [URL]) -> String {
        urls.map(\.lastPathComponent).joined(separator: "\n")
    }

    public static func formatStems(_ urls: [URL]) -> String {
        urls.map { stem(of: $0.lastPathComponent) }.joined(separator: "\n")
    }

    public static func readTextContent(
        of url: URL,
        maxBytes: Int = 2 * 1024 * 1024,
        fileManager: FileManager = .default
    ) throws -> String {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            throw FinderFileOperationError.unreadableContent("目标不是普通文件")
        }
        if let attrs = try? fileManager.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int,
           size > maxBytes {
            throw FinderFileOperationError.fileTooLarge(maxBytes)
        }
        let data = try Data(contentsOf: url)
        if data.count > maxBytes {
            throw FinderFileOperationError.fileTooLarge(maxBytes)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw FinderFileOperationError.unreadableContent("文件不是 UTF-8 文本")
        }
        return text
    }

    public static func validateNewFileName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FinderFileOperationError.invalidFileName("文件名不能为空。")
        }
        guard trimmed != "." && trimmed != ".." else {
            throw FinderFileOperationError.invalidFileName("文件名不能为 . 或 ..。")
        }
        guard !trimmed.contains("/") && !trimmed.contains(":") && !trimmed.contains("\0") else {
            throw FinderFileOperationError.invalidFileName("文件名不能包含 /、: 或空字符。")
        }
        guard trimmed.utf8.count <= 240 else {
            throw FinderFileOperationError.invalidFileName("文件名过长（超过 240 字节）。")
        }
        return trimmed
    }

    /// Creates a new file safely inside `directory` using O_CREAT | O_EXCL so an existing file can never be overwritten.
    /// Also performs case-insensitive collision detection before opening.
    @discardableResult
    public static func createNewFile(
        in directory: URL,
        fileName: String,
        template: NewFileTemplate,
        customContent: String? = nil,
        autoUniqueIfExists: Bool = false,
        fileManager: FileManager = .default
    ) throws -> URL {
        let validatedName = try validateNewFileName(fileName)

        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            throw FinderFileOperationError.directoryNotFound(directory.path)
        }

        let existingEntries = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        let normalizedExisting = Set(existingEntries.map { $0.precomposedStringWithCanonicalMapping.lowercased() })

        let resolvedName: String
        let normalizedRequested = validatedName.precomposedStringWithCanonicalMapping.lowercased()
        if normalizedExisting.contains(normalizedRequested) {
            if !autoUniqueIfExists {
                throw FinderFileOperationError.fileAlreadyExists(validatedName)
            }
            let base = stem(of: validatedName)
            let ext = extensionSuffix(of: validatedName)
            var counter = 2
            var candidate = "\(base) \(counter)\(ext)"
            while normalizedExisting.contains(candidate.precomposedStringWithCanonicalMapping.lowercased()) {
                counter += 1
                candidate = "\(base) \(counter)\(ext)"
            }
            resolvedName = candidate
        } else {
            resolvedName = validatedName
        }

        let targetURL = directory.standardizedFileURL.appendingPathComponent(resolvedName)
        guard targetURL.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else {
            throw FinderFileOperationError.invalidFileName("目标路径超出选定目录。")
        }

        let contentData = Data((customContent ?? template.defaultContent).utf8)
        let fd = open(targetURL.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        if fd < 0 {
            let code = errno
            if code == EEXIST {
                throw FinderFileOperationError.fileAlreadyExists(resolvedName)
            }
            throw FinderFileOperationError.writeFailed(String(cString: strerror(code)))
        }
        defer { close(fd) }

        if !contentData.isEmpty {
            let writeResult = contentData.withUnsafeBytes { rawBuffer -> Int in
                guard let baseAddress = rawBuffer.baseAddress else { return 0 }
                var totalWritten = 0
                while totalWritten < rawBuffer.count {
                    let written = Darwin.write(fd, baseAddress.advanced(by: totalWritten), rawBuffer.count - totalWritten)
                    if written < 0 {
                        return -1
                    }
                    totalWritten += written
                }
                return totalWritten
            }
            if writeResult < 0 {
                let errText = String(cString: strerror(errno))
                try? fileManager.removeItem(at: targetURL)
                throw FinderFileOperationError.writeFailed(errText)
            }
        }

        return targetURL
    }

    /// Safely creates a new subfolder inside `directory` without overwriting any existing item (case-insensitive check).
    @discardableResult
    public static func createNewFolder(
        in directory: URL,
        folderName: String,
        fileManager: FileManager = .default
    ) throws -> URL {
        let validatedName = try validateNewFileName(folderName)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            throw FinderFileOperationError.directoryNotFound(directory.path)
        }
        let existingEntries = (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? []
        let normalizedExisting = Set(existingEntries.map { $0.precomposedStringWithCanonicalMapping.lowercased() })
        if normalizedExisting.contains(validatedName.precomposedStringWithCanonicalMapping.lowercased()) {
            throw FinderFileOperationError.fileAlreadyExists(validatedName)
        }
        let targetURL = directory.standardizedFileURL.appendingPathComponent(validatedName, isDirectory: true)
        guard targetURL.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else {
            throw FinderFileOperationError.invalidFileName("目标路径超出选定目录。")
        }
        try fileManager.createDirectory(at: targetURL, withIntermediateDirectories: false)
        return targetURL
    }
}
