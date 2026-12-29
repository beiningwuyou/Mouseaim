import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A basket is a session-only list of references. Clearing it never changes the
/// filesystem. Reject a replacement at the same path until it is added again.
public struct FileBasket: Sendable {
    public struct Item: Sendable, Identifiable, Hashable {
        public var id: String { url.path }
        public fileprivate(set) var url: URL
        fileprivate let identity: FileTransfer.Identity

        public var isAvailable: Bool {
            (try? FileTransfer.Identity(url)) == identity
        }
    }

    public private(set) var items: [Item] = []
    public var urls: [URL] { items.map(\.url) }

    /// Show just enough of the parent folder to distinguish same-named files.
    public var sourceLabels: [String: String] {
        let groups = Dictionary(grouping: items) { $0.url.lastPathComponent }
        var labels: [String: String] = [:]
        for group in groups.values where group.count > 1 {
            let paths = group.map { $0.url.deletingLastPathComponent().pathComponents }
            var depth = 1
            let maximum = paths.map(\.count).max() ?? 1
            while depth < maximum && Set(paths.map { $0.suffix(depth) }).count < group.count {
                depth += 1
            }
            for (index, item) in group.enumerated() {
                let components = paths[index].suffix(depth)
                labels[item.id] = components.last?.hasPrefix("Mouseaim-Photos-") == true
                    ? "照片 · \(index + 1)" : NSString.path(withComponents: Array(components))
            }
        }
        return labels
    }

    public init(_ urls: [URL] = []) {
        add(urls)
    }

    /// Returns the number of invalid or inaccessible URLs, excluding duplicates.
    @discardableResult
    public mutating func add(_ urls: [URL]) -> Int {
        var positions = Dictionary(uniqueKeysWithValues: items.indices.map { (items[$0].id, $0) })
        var skipped = 0
        for url in urls {
            guard url.isFileURL, ["", "localhost"].contains(url.host ?? ""),
                  url.path.hasPrefix("/"), !url.path.contains("\0"),
                  !url.pathComponents.contains(".."), url.path != "/",
                  let identity = try? FileTransfer.Identity(url) else {
                skipped += 1
                continue
            }
            let item = Item(url: url.standardizedFileURL, identity: identity)
            if let index = positions[item.id] {
                items[index] = item
            } else {
                positions[item.id] = items.count
                items.append(item)
            }
        }
        return skipped
    }

    public mutating func remove(_ item: Item) {
        items.removeAll { $0.id == item.id }
    }

    /// A new immutable attachment replaces a previous pin in its original slot.
    /// Old URLs may still be held by other apps, so never overwrite their files.
    public mutating func addAttachment(_ file: FileBasketAttachment, replacing previous: Item?) -> Item? {
        guard let item = FileBasket([file.url]).items.first, !items.contains(where: { $0.id == item.id }) else { return nil }
        if let previous, let index = items.firstIndex(of: previous) {
            items[index] = item
        } else {
            items.append(item)
        }
        return item
    }

    public mutating func clear() {
        items.removeAll()
    }

    /// A moved folder may contain individual files already in the basket.
    @discardableResult
    public mutating func updateAfterMove(_ mapping: [URL: URL]) -> [Item: Item] {
        guard !mapping.isEmpty else { return [:] }
        let moves = mapping.map { ($0.key.standardizedFileURL.path, $0.value.standardizedFileURL) }
            .sorted { $0.0.count > $1.0.count }
        var seen = Set<String>()
        var moved: [Item: Item] = [:]
        items = items.compactMap { item in
            var updated = item
            if let (old, new) = moves.first(where: { item.id == $0.0 || item.id.hasPrefix($0.0 + "/") }) {
                let suffix = item.id.dropFirst(old.count)
                updated.url = URL(fileURLWithPath: new.path + suffix, isDirectory: item.url.hasDirectoryPath)
            }
            guard seen.insert(updated.id).inserted else { return nil }
            if updated != item { moved[item] = updated }
            return updated
        }
        return moved
    }
}

private struct BasketError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// An excerpt already has its original text. Only the explicit “复制文本内容”
/// command needs to open user files. Prepare the entire batch before publishing.
public enum BasketText {
    private static let fileLimit = 2 * 1024 * 1024
    private static let totalLimit = 8 * 1024 * 1024

    public static func combined(_ items: [FileBasket.Item], excerpts: [FileBasket.Item: String] = [:]) throws -> String {
        guard !items.isEmpty else { throw BasketError("请先收集文本文件。") }
        var output = ""
        for (index, item) in items.enumerated() {
            try Task.checkCancellation()
            if index > 0 { output += "\n\n" }
            if let text = excerpts[item] {
                guard text.utf8.count <= totalLimit - output.utf8.count else {
                    throw BasketError("合并文本超过 8 MB，请分批复制。")
                }
                output += text
                continue
            }
            if items.count > 1 {
                guard item.url.path.rangeOfCharacter(from: .newlines) == nil else {
                    throw BasketError("文件路径含换行，无法合并文本。")
                }
                output += "--- \(item.url.path) ---\n"
            }
            output += try read(item, remaining: totalLimit - output.utf8.count)
        }
        return output
    }

    private static func read(_ item: FileBasket.Item, remaining: Int) throws -> String {
        let name = item.url.lastPathComponent
        let changed = BasketError("「\(name)」已变动，请重新收集。")
        guard item.isAvailable else { throw changed }
        // Check the opened descriptor as well as the path. A replacement
        // symlink or FIFO must never redirect or block a read.
        let fd = open(item.url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw BasketError("无法读取「\(name)」，请检查文件与权限。") }
        defer { close(fd) }
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
              (try? FileTransfer.Identity(before)) == item.identity else {
            throw BasketError("「\(name)」不是可用的普通文件。")
        }
        guard before.st_size <= fileLimit else { throw BasketError("「\(name)」超过 2 MB。") }
        guard before.st_size <= remaining else { throw BasketError("合并文本超过 8 MB，请分批复制。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var data = Data()
        while data.count < before.st_size {
            try Task.checkCancellation()
            guard let chunk = try? handle.read(upToCount: Int(before.st_size) - data.count),
                  !chunk.isEmpty else { throw BasketError("无法完整读取「\(name)」。") }
            data.append(chunk)
        }
        var after = stat()
        guard fstat(fd, &after) == 0, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              item.isAvailable else { throw changed }
        // Preserve a leading BOM and reject any replacement of invalid bytes.
        let text = String(decoding: data, as: UTF8.self)
        guard !data.contains(where: { $0 < 0x20 && ![9, 10, 12, 13].contains($0) }),
              text.utf8.elementsEqual(data) else {
            throw BasketError("「\(name)」不是 UTF-8 纯文本。")
        }
        return text
    }
}

/// Only non-file input needs materialising. Keep these alive until shutdown so
/// that a paste or another application's deferred upload still works after Clear.
public final class FileBasketAttachment: Sendable {
    public let url: URL
    private let identity: FileTransfer.Identity

    public convenience init(text: String) throws {
        guard !text.isEmpty else { throw BasketError("没有可暂存的文本。") }
        try self.init(data: Data(text.utf8), title: "文本", ext: "txt")
    }

    public convenience init(image: Data) throws {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
              let raw = CGImageSourceGetType(source),
              let type = UTType(raw as String),
              [.png, .jpeg, .gif, .heic, .tiff, .webP].contains(type),
              let ext = type.preferredFilenameExtension,
              CGImageSourceCopyPropertiesAtIndex(source, 0, nil) != nil else {
            throw BasketError("无法识别图片格式。")
        }
        try self.init(data: image, title: "图片", ext: ext)
    }

    private convenience init(data: Data, title: String, ext: String) throws {
        try self.init(name: "\(title)-\(UUID().uuidString.prefix(8)).\(ext)") {
            try data.write(to: $0, options: .withoutOverwriting)
        }
    }

    fileprivate init(name: String, write: (URL) throws -> Void) throws {
        let token = UUID().uuidString
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Mouseaim-Basket-\(token)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        url = directory.appendingPathComponent(name)
        do {
            try write(url)
            identity = try FileTransfer.Identity(url)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    deinit {
        // A move can put this item outside our scratch folder. Never follow it,
        // delete a later replacement, or recursively remove the folder.
        if (try? FileTransfer.Identity(url)) == identity { _ = unlink(url.path) }
        _ = rmdir(url.deletingLastPathComponent().path)
    }
}

public enum FileBasketArchive {
    /// Build a ZIP privately on the destination volume. Only stage duplicate
    /// basenames that need numbering. Other sources stream straight into tar.
    public static func create(_ sources: [URL], at destination: URL) throws {
        guard destination.isFileURL, ["", "localhost"].contains(destination.host ?? ""),
              destination.pathExtension.lowercased() == "zip",
              !destination.path.contains("\0"), !destination.pathComponents.contains("..") else {
            throw BasketError("请指定 ZIP 文件的保存位置。")
        }
        let fm = FileManager.default
        let work = destination.deletingLastPathComponent()
            .appendingPathComponent(".macmouse-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }

        let plan = try FileTransfer.preview(sources: sources, to: work, operation: .copy)
        let archive = work.appendingPathComponent(UUID().uuidString + ".zip")
        var arguments = ["--format", "zip", "-cf", archive.path]
        for entry in plan.entries {
            let url = entry.isRenamed ? entry.destination : entry.source
            if entry.isRenamed { try fm.copyItem(at: entry.source, to: url) }
            // Absolute -C directories plus ./ names keep archive paths relative
            // and ensure files named like command options stay plain filenames.
            arguments += ["-C", url.deletingLastPathComponent().path, "./" + url.lastPathComponent]
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw BasketError("压缩失败，请检查文件权限和磁盘剩余空间。")
        }
        guard renamex_np(archive.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw FinderFileOperationError.fileAlreadyExists(destination.lastPathComponent) }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}


/// Keep the originals in collection order. Each folder is replaced by its own
/// temporary ZIP; existing files (including ZIPs) are passed through unchanged.
public struct FileBasketShare: Sendable {
    public let urls: [URL]
    public let archives: [FileBasketAttachment]

    public init(items: [FileBasket.Item]) throws {
        guard !items.isEmpty, items.allSatisfy(\.isAvailable) else {
            throw BasketError("项目已变化，请重新收集后再分享。")
        }
        var files = [URL]()
        var temporary = [FileBasketAttachment]()
        var names = Set(items.filter { !$0.identity.directory }.map { $0.url.lastPathComponent.lowercased() })
        for item in items {
            try Task.checkCancellation()
            guard item.identity.directory else { files.append(item.url); continue }
            var stem = item.url.lastPathComponent
            while stem.utf8.count > 235 { stem.removeLast() }
            if stem.isEmpty || stem.hasPrefix(".") { stem = "文件夹" + stem }
            var name = stem + ".zip"
            var number = 2
            while !names.insert(name.lowercased()).inserted {
                name = "\(stem) \(number).zip"
                number += 1
            }
            let archive = try FileBasketAttachment(name: name) { output in
                guard item.isAvailable else { throw BasketError("文件夹已变化，请重新收集。") }
                try FileBasketArchive.create([item.url], at: output)
            }
            temporary.append(archive)
            files.append(archive.url)
        }
        guard items.allSatisfy(\.isAvailable) else {
            throw BasketError("项目已变化，请重新收集后再分享。")
        }
        urls = files
        archives = temporary
    }
}
