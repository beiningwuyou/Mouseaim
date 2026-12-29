import Darwin
import Foundation
import ImageIO
import MacMouseCore
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Load only the item that survived the hover delay. All file access, including
/// metadata checks, happens off the main actor. No preview changes the pasteboard.
enum BasketPreviewContent: Sendable {
    case image(CGImage)
    case text(String, truncated: Bool)
    case file(String)
    case unavailable

    static func load(_ item: FileBasket.Item, excerpt: String?) async -> Self {
        guard !Task.isCancelled else { return .unavailable }
        let task = Task.detached(priority: .userInitiated) { await inspect(item, excerpt: excerpt) }
        return await withTaskCancellationHandler {
            let result = await task.value
            return Task.isCancelled ? .unavailable : result
        } onCancel: { task.cancel() }
    }

    private static func inspect(_ item: FileBasket.Item, excerpt: String?) async -> Self {
        // macOS's system /tmp and /var aliases cover the basket's own files.
        // Reject symlinks anywhere else, even in a parent directory.
        let original = item.url.path
        let path = original.hasPrefix("/tmp/") || original.hasPrefix("/var/") ? "/private" + original : original
        let flags = O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC
        let metadata = open(path, O_EVTONLY | flags)
        guard metadata >= 0 else { return .unavailable }
        defer { close(metadata) }
        var info = stat()
        var volume = statfs()
        guard !Task.isCancelled, fstat(metadata, &info) == 0, fstatfs(metadata, &volume) == 0,
              item.isAvailable else { return .unavailable }
        if info.st_mode & S_IFMT == S_IFDIR { return .file("文件夹") }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { return .unavailable }
        let ext = item.url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext)
        let size = ByteCountFormatter.string(fromByteCount: info.st_size, countStyle: .file)
        let fallback = Self.file("\(type?.localizedDescription ?? "文件") · \(size)")
        guard volume.f_flags & UInt32(MNT_LOCAL) != 0, info.st_flags & UInt32(SF_DATALESS) == 0,
              !path.contains("/Library/CloudStorage/"), !path.contains("/Library/Mobile Documents/"),
              !FileManager.default.isUbiquitousItem(at: item.url) else { return fallback }
        if let excerpt { return textPreview(excerpt) }
        guard !Task.isCancelled, info.st_size > 0 else { return fallback }

        let content: Self
        if type == .pdf || type?.conforms(to: .movie) == true ||
            ["rtf", "pages", "numbers", "key", "docx", "xlsx", "pptx"].contains(ext) {
            // Ask for a still thumbnail only. No player, preview window or playback.
            guard info.st_size <= 512 * 1024 * 1024 else { return fallback }
            let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 400, height: 400),
                                                       scale: 2, representationTypes: .thumbnail)
            let result = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
            content = result.map { .image($0.cgImage) } ?? fallback
        } else {
            let photo = type?.conforms(to: .image) == true && type != .svg
            let text = type?.conforms(to: .text) == true || ["md", "log", "json", "yaml", "yml"].contains(ext)
            guard text || (photo && info.st_size <= ClipboardContent.maxImageBytes) else { return fallback }
            let fd = open(path, O_RDONLY | flags)
            guard fd >= 0 else { return .unavailable }
            defer { close(fd) }
            guard sameRevision(fd, as: info), !Task.isCancelled else { return .unavailable }
            let count = photo ? Int(info.st_size) : min(8192, Int(info.st_size))
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            guard let bytes = try? handle.read(upToCount: count), bytes.count == count,
                  !Task.isCancelled else { return .unavailable }
            if photo {
                content = imagePreview(bytes) ?? fallback
            } else {
                content = fileText(bytes, truncated: info.st_size > count) ?? fallback
            }
        }
        guard !Task.isCancelled, sameRevision(metadata, as: info), item.isAvailable else { return .unavailable }
        return content
    }

    private static func sameRevision(_ fd: Int32, as before: stat) -> Bool {
        var current = stat()
        return fstat(fd, &current) == 0 && current.st_mode & S_IFMT == S_IFREG &&
            current.st_dev == before.st_dev && current.st_ino == before.st_ino &&
            current.st_size == before.st_size && current.st_flags & UInt32(SF_DATALESS) == 0 &&
            current.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec &&
            current.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec
    }

    private static func imagePreview(_ bytes: Data) -> Self? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= ClipboardContent.maxPixels / height,
              !Task.isCancelled else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                       kCGImageSourceCreateThumbnailWithTransform: true,
                                       kCGImageSourceThumbnailMaxPixelSize: 800]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(Self.image)
    }

    private static func fileText(_ bytes: Data, truncated: Bool) -> Self? {
        guard !bytes.contains(where: { $0 < 0x20 && ![9, 10, 12, 13].contains($0) }) else { return nil }
        // A bounded read can end in the middle of a four-byte UTF-8 scalar.
        for omitted in 0...(truncated ? 3 : 0) {
            if let value = String(data: bytes.dropLast(omitted), encoding: .utf8) {
                return textPreview(value, truncated: truncated)
            }
        }
        return nil
    }

    private static func textPreview(_ text: String, truncated: Bool = false) -> Self {
        let prefix = text.prefix(1024)
        return .text(String(prefix), truncated: truncated || prefix.endIndex != text.endIndex)
    }
}
