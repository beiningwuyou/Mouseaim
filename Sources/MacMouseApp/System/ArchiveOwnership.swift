import Darwin
import Foundation

/// A receipt travels with each file. A copied receipt cannot authorize a
/// different inode, directory, name or revision. No user content is read.
enum ArchiveOwnership {
    private static let attribute = "local.mouseaim.archive.v1"

    struct Item: Identifiable, Equatable, Sendable {
        let url: URL
        let bytes: Int64
        let modified: Date
        fileprivate let receipt: Data
        var id: URL { url }
    }

    struct Usage: Sendable {
        var count = 0
        var bytes: Int64 = 0
        var eligible: [Item] = []
        var unreadable = false

        func expired(days: Int, now: Date = Date()) -> [Item] {
            guard days > 0 else { return [] }
            let cutoff = now.addingTimeInterval(-Double(days) * 86400)
            return eligible.filter { $0.modified <= cutoff }
        }
    }

    private static func inspect(_ url: URL, mark: Bool = false) -> Item? {
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.utf8.contains(0) else { return nil }
        // Ask only for metadata. Do not open the data fork of a cloud file.
        let fd = open(url.path, O_EVTONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_nlink == 1, info.st_uid == getuid() else { return nil }
        var parent = stat()
        guard lstat(url.deletingLastPathComponent().path, &parent) == 0,
              parent.st_mode & S_IFMT == S_IFDIR else { return nil }
        let stamp = [
            String(info.st_dev), String(info.st_ino), String(parent.st_dev), String(parent.st_ino),
            String(info.st_birthtimespec.tv_sec), String(info.st_birthtimespec.tv_nsec),
            String(info.st_mtimespec.tv_sec), String(info.st_mtimespec.tv_nsec),
            String(info.st_size), url.lastPathComponent.precomposedStringWithCanonicalMapping
        ].joined(separator: "|")
        let receipt = Data(stamp.utf8)
        if mark {
            _ = receipt.withUnsafeBytes { fsetxattr(fd, attribute, $0.baseAddress, $0.count, 0, 0) }
            return nil
        }
        var recorded = Data(count: receipt.count)
        let length = recorded.withUnsafeMutableBytes { fgetxattr(fd, attribute, $0.baseAddress, $0.count, 0, 0) }
        guard length == receipt.count, recorded == receipt else { return nil }
        let date = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
        return Item(url: url, bytes: info.st_size, modified: date, receipt: receipt)
    }

    static func mark(_ url: URL) {
        // Filesystems without xattrs are deliberately read-only in this manager.
        _ = inspect(url, mark: true)
    }

    static func usage(in root: URL, folder: CaptureArchive.Folder) -> Usage {
        var usage = Usage()
        guard root.isFileURL, root.path != "/", !root.path.utf8.contains(0) else {
            usage.unreadable = true
            return usage
        }
        let directory = root.appendingPathComponent(folder.rawValue, isDirectory: true)
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else {
            usage.unreadable = errno != ENOENT
            return usage
        }
        defer { close(fd) }
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                       options: .skipsHiddenFiles) else {
            usage.unreadable = true
            return usage
        }
        for file in files {
            if Task.isCancelled { break }
            var info = stat()
            guard fstatat(fd, file.lastPathComponent, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG else { continue }
            usage.count += 1
            usage.bytes += info.st_size
            guard let item = inspect(file) else { continue }
            usage.eligible.append(item)
        }
        usage.eligible.sort { $0.modified < $1.modified }
        return usage
    }

    /// Revalidate each item at confirmation. Never fall back to unlinking if
    /// the volume is offline, changed, or does not provide a Trash.
    static func moveToTrash(_ items: [Item],
                            trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) -> Int {
        var moved = 0
        for item in items where inspect(item.url) == item {
            do {
                try trash(item.url)
                moved += 1
            } catch { continue }
        }
        return moved
    }
}
