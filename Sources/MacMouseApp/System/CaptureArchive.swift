import AppKit
import MacMouseCore

/// These choices belong to this Mac, not to a portable mouse profile.
@MainActor
final class CaptureArchive: ObservableObject {
    enum Folder: String, CaseIterable { case pictures = "图片", movies = "视频", text = "剪贴板" }
    enum AfterCapture: String, CaseIterable {
        case offer = "显示贴图按钮"
        case pin = "自动贴到桌面"
        case review = "先编辑再复制"
    }

    static let defaultRoot = URL.documentsDirectory.appendingPathComponent("MouseAim", isDirectory: true)
    private let defaults: UserDefaults
    private let writer: ArchiveWriter
    var onError: ((String) -> Void)?
    var beforeEnablingText: (() -> Void)?
    @Published private(set) var root: URL
    @Published var behavior: AfterCapture {
        didSet { defaults.set(behavior.rawValue, forKey: "capture.behavior") }
    }
    @Published var recordingProfile: RecordingProfile {
        didSet { defaults.set(recordingProfile.rawValue, forKey: "capture.recordingProfile") }
    }
    @Published var archiveText: Bool {
        willSet { if newValue && !archiveText { beforeEnablingText?() } }
        didSet { defaults.set(archiveText, forKey: "capture.text") }
    }
    @Published private(set) var warning: String?

    init(support: URL, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        writer = ArchiveWriter(support: support)
        root = defaults.url(forKey: "capture.directory").flatMap { $0.isFileURL ? $0 : nil } ?? Self.defaultRoot
        behavior = defaults.string(forKey: "capture.behavior").flatMap(AfterCapture.init) ?? .offer
        recordingProfile = defaults.string(forKey: "capture.recordingProfile").flatMap(RecordingProfile.init) ?? .smooth
        // Preserve an explicit preference and existing text archives from older builds.
        // On a new installation recording to plain text requires an opt-in.
        let usedTextArchive = FileManager.default.fileExists(atPath: support.appendingPathComponent("recent-text-files.json").path)
        archiveText = defaults.object(forKey: "capture.text") as? Bool ?? usedTextArchive
    }

    func directory(_ folder: Folder) -> URL { root.appendingPathComponent(folder.rawValue, isDirectory: true) }

    func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = root.deletingLastPathComponent()
        panel.prompt = "使用此文件夹"
        panel.message = "在所选位置创建「图片」「视频」「剪贴板」。已有文件保留原位。"
        if panel.runModal() == .OK, let url = panel.url { setRoot(url) }
    }

    func setRoot(_ url: URL) {
        do {
            try ArchiveWriter.prepare(url)
            defaults.set(url, forKey: "capture.directory")
            root = url
            warning = nil
        } catch { report("无法创建存档文件夹，请选择可写位置。") }
    }

    func open(_ folder: Folder? = nil) {
        do {
            try ArchiveWriter.prepare(root)
            guard NSWorkspace.shared.open(folder.map(directory) ?? root) else { throw CocoaError(.fileReadUnknown) }
            warning = nil
        } catch { report("无法打开存档，请在「截图与贴图」检查存档位置和权限。") }
    }

    func recordingDirectory() throws -> URL {
        try ArchiveWriter.prepare(root)
        return directory(.movies)
    }

    func save(_ png: Data, id: UUID) {
        submit { [root] storage in try storage.image(png, id: id, root: root) }
    }

    /// Publishing a private draft requires a receipt from the writer. Enqueuing
    /// the work alone doesn't mean the user has a saved copy.
    func saveDraft(_ png: Data, id: UUID) async -> Bool {
        await withCheckedContinuation { continuation in
            writer.enqueue({ [root] storage in try storage.image(png, id: id, root: root) }) { [weak self] error in
                if let error { self?.report(error) }
                continuation.resume(returning: error == nil)
            }
        }
    }

    func saveText(_ text: String) {
        guard archiveText, !text.isEmpty, text.utf8.count <= ClipboardContent.maxTextBytes else { return }
        submit { [root] storage in try storage.text(text, root: root) }
    }

    private func submit(_ operation: @escaping @Sendable (ArchiveWriter) throws -> Void) {
        writer.enqueue(operation) { [weak self] message in
            if let message { self?.report(message) }
        }
    }

    private func report(_ message: String) {
        guard warning != message else { return }
        warning = message
        onError?(message)
    }

    func flush() { writer.flush() }
}

/// The serial queue preserves capture/edit ordering without doing disk I/O in the mouse tap.
private final class ArchiveWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.macmouse.capture-archive", qos: .utility)
    private let ledger: URL
    private var pictures: [UUID: Receipt] = [:]
    private var recent: [Receipt]?
    private struct Receipt: Codable, Equatable {
        let url: URL
        let inode: UInt64
        let device: Int32
        let modified: Int
        let ns: Int
        let size: Int64

        init(_ url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                throw CocoaError(.fileReadUnknown)
            }
            self.url = url
            inode = info.st_ino
            device = info.st_dev
            modified = info.st_mtimespec.tv_sec
            ns = info.st_mtimespec.tv_nsec
            size = info.st_size
        }

        var unchanged: Bool { (try? Receipt(url)) == self }
    }

    init(support: URL) { ledger = support.appendingPathComponent("recent-text-files.json") }

    func enqueue(_ work: @escaping @Sendable (ArchiveWriter) throws -> Void,
                 completion: @escaping @MainActor @Sendable (String?) -> Void) {
        queue.async {
            do {
                try work(self)
                Task { @MainActor in completion(nil) }
            }
            catch let problem {
                let message = (problem as? ArchiveIssue)?.message ?? "本地存档写入失败，请在「截图与贴图」检查存档位置、空间和权限。"
                Task { @MainActor in completion(message) }
            }
        }
    }

    func flush() { queue.sync {} }

    private struct ArchiveIssue: Error { let message: String }

    static func prepare(_ root: URL) throws {
        guard root.isFileURL, root.path != "/" else { throw CocoaError(.fileWriteInvalidFileName) }
        for folder in CaptureArchive.Folder.allCases {
            let url = root.appendingPathComponent(folder.rawValue, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isWritableKey])
            guard values.isSymbolicLink != true, values.isDirectory == true, values.isWritable == true else {
                throw CocoaError(.fileWriteNoPermission)
            }
        }
    }

    private func create(_ data: Data, prefix: String, ext: String, folder: URL) throws -> Receipt {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
        let name = "\(prefix) \(formatter.string(from: Date())) \(UUID().uuidString.prefix(8)).\(ext)"
        let url = folder.appendingPathComponent(name)
        try data.write(to: url, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        ArchiveOwnership.mark(url)
        return try Receipt(url)
    }

    func image(_ png: Data, id: UUID, root: URL) throws {
        if let old = pictures[id], old.unchanged {
            // Stage the bytes before the last identity check. A large PNG can
            // take long enough to write for Finder or Preview to replace it.
            let staged = old.url.deletingLastPathComponent().appendingPathComponent(".\(UUID()).tmp")
            try png.write(to: staged, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: staged) }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.path)
            if old.unchanged {
                guard rename(staged.path, old.url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
                ArchiveOwnership.mark(old.url)
                pictures[id] = try Receipt(old.url)
                return
            }
        }
        // A file moved, replaced or edited in Finder no longer belongs to this session.
        let conflict = pictures[id] != nil
        try Self.prepare(root)
        let folder = root.appendingPathComponent(CaptureArchive.Folder.pictures.rawValue, isDirectory: true)
        pictures[id] = try create(png, prefix: "截图", ext: "png", folder: folder)
        if conflict { throw ArchiveIssue(message: "原文件已移动或更改，编辑结果已另存。请检查原图。") }
    }

    func text(_ text: String, root: URL) throws {
        try Self.prepare(root)
        let folder = root.appendingPathComponent(CaptureArchive.Folder.text.rawValue, isDirectory: true)
        // Store only file receipts, never the clipboard text, in Application Support.
        if recent == nil {
            recent = (try? JSONDecoder().decode([Receipt].self, from: Data(contentsOf: ledger))) ?? []
        }
        let receipt = try create(Data(text.utf8), prefix: "文字", ext: "txt", folder: folder)
        var entries = recent ?? []
        entries.append(receipt)
        let current = entries.filter { $0.url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL }
        for expired in current.dropLast(ClipboardHistoryBuffer.capacity) {
            if expired.url.lastPathComponent.hasPrefix("文字 "), expired.url.pathExtension == "txt", expired.unchanged {
                try FileManager.default.removeItem(at: expired.url)
            }
            entries.removeAll { $0 == expired }
        }
        recent = entries
        try FileManager.default.createDirectory(at: ledger.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: ledger, options: .atomic)
    }
}
