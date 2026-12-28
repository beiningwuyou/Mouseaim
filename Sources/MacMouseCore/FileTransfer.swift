import Darwin
import Foundation

/// A plan names the exact destinations shown at confirmation. Execution never
/// invents a different filename, overwrites a collision, or automatically deletes
/// the source after a cross-volume copy.
public enum FileTransfer {
    public enum Operation: Sendable {
        case copy, move
    }

    public struct Entry: Sendable, Identifiable {
        public var id: String { source.path }
        public let source: URL
        public let destination: URL
        public var isRenamed: Bool { source.lastPathComponent != destination.lastPathComponent }

        fileprivate let item: Identity
        fileprivate let from: Identity
        fileprivate let to: Identity

        fileprivate var reversed: Entry {
            Entry(source: destination, destination: source, item: item, from: to, to: from)
        }
    }

    public struct Plan: Sendable {
        public let operation: Operation
        public let entries: [Entry]
    }

    public struct Failure: Sendable, Identifiable {
        public var id: String { entry.id }
        public let entry: Entry
        public let message: String
    }

    public struct Report: Sendable {
        public let completed: [Entry]
        public let failures: [Failure]
        /// Undo only the entries actually moved, even after a partial failure.
        public let undo: Plan?
        /// If undo was interrupted, retain only moves that still need restoring.
        public let retry: Plan?
    }

    private struct Problem: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    // Include birth time because a replaced item can reuse an inode. A link is
    // itself the item being moved, while parent directories must follow links.
    struct Identity: Hashable, Sendable {
        let device: dev_t
        let inode: ino_t
        let birthSeconds: Int
        let birthNanoseconds: Int
        let directory: Bool

        init(_ url: URL, follow: Bool = false) throws {
            var info = stat()
            let result = follow ? stat(url.path, &info) : lstat(url.path, &info)
            guard result == 0 else { throw Problem("无法访问「\(url.lastPathComponent)」，请检查路径和权限。") }
            try self.init(info)
        }

        init(_ info: stat) throws {
            let kind = info.st_mode & S_IFMT
            guard kind == S_IFREG || kind == S_IFDIR || kind == S_IFLNK else {
                throw Problem("不支持传输设备、管道或套接字。")
            }
            device = info.st_dev
            inode = info.st_ino
            birthSeconds = info.st_birthtimespec.tv_sec
            birthNanoseconds = info.st_birthtimespec.tv_nsec
            directory = kind == S_IFDIR
        }
    }

    private static func checkURL(_ url: URL) throws {
        guard url.isFileURL, ["", "localhost"].contains(url.host ?? ""),
              url.path.hasPrefix("/"), !url.path.contains("\0"),
              !url.pathComponents.dropFirst().contains(where: { $0 == ".." || $0.contains("/") || $0.contains("\0") })
        else { throw Problem("请选择本地文件或文件夹。") }
    }

    private static func checkAncestors(of directory: URL, excluding excluded: Set<Identity>) throws {
        guard !excluded.isEmpty else { return }
        var current = directory.resolvingSymlinksInPath()
        while true {
            guard !excluded.contains(try Identity(current, follow: true)) else {
                throw Problem("文件夹不能包含目标目录或其他选中的项目。")
            }
            guard current.path != "/" else { break }
            current.deleteLastPathComponent()
        }
    }

    public static func preview(sources: [URL], to directory: URL, operation: Operation) throws -> Plan {
        try checkURL(directory)
        let target = try Identity(directory, follow: true)
        guard target.directory else { throw Problem("请指定目标文件夹。") }
        guard !sources.isEmpty else { throw Problem("请先选择文件或文件夹。") }

        var names = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path).map { $0.lowercased() })
        var seen = Set<String>()
        var entries = [Entry]()
        for source in sources {
            try checkURL(source)
            guard seen.insert(source.path).inserted else { continue }
            let name = source.lastPathComponent
            guard !["", "/", ".", ".."].contains(name) else { throw Problem("不能传输磁盘根目录。") }
            let item = try Identity(source)
            let from = try Identity(source.deletingLastPathComponent(), follow: true)
            if operation == .move {
                guard from != target else { throw Problem("「\(name)」已在目标文件夹中。") }
                guard item.device == target.device else { throw Problem("跨磁盘传输请使用「复制到」，保留原件。") }
            }

            var candidate = name
            var suffix = 2
            while !names.insert(candidate.lowercased()).inserted {
                let base = item.directory ? name : FinderFileOperations.stem(of: name)
                let ext = item.directory ? "" : FinderFileOperations.extensionSuffix(of: name)
                candidate = "\(base) \(suffix)\(ext)"
                suffix += 1
            }
            let destination = directory.appendingPathComponent(candidate, isDirectory: item.directory)
            entries.append(Entry(source: source, destination: destination, item: item, from: from, to: target))
        }

        let folders = Set(entries.lazy.map(\.item).filter(\.directory))
        try checkAncestors(of: directory, excluding: folders)
        if !folders.isEmpty && entries.count > 1 {
            for parent in Set(entries.map({ $0.source.deletingLastPathComponent() })) {
                try checkAncestors(of: parent, excluding: folders)
            }
        }
        return Plan(operation: operation, entries: entries)
    }

    public static func execute(_ plan: Plan) -> Report {
        var completed = [Entry]()
        var failures = [Failure]()
        for entry in plan.entries {
            do {
                try perform(entry, operation: plan.operation)
                completed.append(entry)
            } catch {
                failures.append(Failure(entry: entry, message: error.localizedDescription))
            }
        }
        let undo = plan.operation == .move && !completed.isEmpty
            ? Plan(operation: .move, entries: completed.map(\.reversed)) : nil
        let retry = failures.isEmpty ? nil : Plan(operation: plan.operation, entries: failures.map(\.entry))
        return Report(completed: completed, failures: failures, undo: undo, retry: retry)
    }

    private static func perform(_ entry: Entry, operation: Operation) throws {
        let parent = entry.destination.deletingLastPathComponent()
        guard try Identity(entry.source) == entry.item,
              try Identity(entry.source.deletingLastPathComponent(), follow: true) == entry.from,
              try Identity(parent, follow: true) == entry.to else {
            throw Problem("预览后项目或目录已更换，请重新选择。")
        }
        if entry.item.directory {
            try checkAncestors(of: parent, excluding: [entry.item])
        }

        // lstat includes dangling symlinks that fileExists would miss.
        var info = stat()
        guard lstat(entry.destination.path, &info) != 0, errno == ENOENT else {
            throw Problem("目标名称已被占用或无法访问，未覆盖。")
        }
        switch operation {
        case .copy:
            try FileManager.default.copyItem(at: entry.source, to: entry.destination)
        case .move:
            // Keep the no-clobber check atomic with rename, including on undo.
            guard renamex_np(entry.source.path, entry.destination.path, UInt32(RENAME_EXCL)) == 0 else {
                let code = errno
                if code == EEXIST { throw Problem("目标名称已被占用，未覆盖。") }
                if code == ENOTSUP || code == EXDEV { throw Problem("此磁盘不支持安全移动，请改用「复制到」。") }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
        }
    }
}
