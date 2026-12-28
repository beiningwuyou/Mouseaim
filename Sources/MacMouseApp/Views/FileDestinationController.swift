import AppKit
import MacMouseCore
import SwiftUI

enum FileDestinationMode {
    case open, copy, move

    var title: String {
        switch self {
        case .open: "常用目录"
        case .copy: "复制到"
        case .move: "移动到"
        }
    }
}

@MainActor
final class FileDestinationController: NSObject, ObservableObject, NSWindowDelegate {
    var onMoved: (([URL: URL]) -> Void)?

    @Published private(set) var mode: FileDestinationMode
    @Published private(set) var sources: [URL]
    @Published private(set) var favorites: [URL]
    @Published private(set) var recent: [URL]
    @Published private(set) var finderWindows: [URL] = []
    @Published private(set) var preview: FileTransfer.Plan?
    @Published private(set) var lastMove: FileTransfer.Plan?
    @Published private(set) var report: FileTransfer.Report?
    @Published private(set) var undoing = false
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published var query = ""

    private static let favoritesKey = "fileDestinations.favorites"
    private static let recentKey = "fileDestinations.recent"
    private let defaults: UserDefaults
    private var panel: NSPanel?
    private var finderTask: Task<Void, Never>?

    init(sources: [URL] = [], mode: FileDestinationMode = .open, defaults: UserDefaults = .standard) {
        self.sources = sources
        self.mode = mode
        self.defaults = defaults
        func load(_ key: String) -> [URL] {
            (defaults.stringArray(forKey: key) ?? []).filter { $0.hasPrefix("/") }
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
        favorites = load(Self.favoritesKey)
        recent = load(Self.recentKey)
    }

    func show(sources: [URL], mode: FileDestinationMode, destination: URL? = nil) {
        guard !busy, panel?.attachedSheet == nil else {
            panel?.makeKeyAndOrderFront(nil)
            return
        }
        self.sources = sources
        self.mode = mode
        query = ""
        resetPreview()
        let window = panel ?? NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 610, height: 460),
            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false
        )
        if panel == nil {
            window.title = "Mouseaim"
            window.delegate = self
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.isFloatingPanel = true
            window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            window.contentView = NSHostingView(rootView: FileDestinationView(model: self))
            if let bounds = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })?.visibleFrame {
                window.setFrameOrigin(NSPoint(x: bounds.midX - window.frame.width / 2,
                                              y: bounds.midY - window.frame.height / 2))
            } else {
                window.center()
            }
            panel = window
        }
        window.makeKeyAndOrderFront(nil)
        finderTask?.cancel()
        finderWindows = []
        finderTask = Task { [weak self] in
            let folders = await Task.detached(priority: .userInitiated) { Self.windowFolders() }.value
            guard !Task.isCancelled else { return }
            self?.finderWindows = folders
        }
        if let destination, mode != .open { choose(destination) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !busy }

    func windowWillClose(_ notification: Notification) {
        finderTask?.cancel()
        finderTask = nil
        panel?.contentView = nil
        panel = nil
        sources = []
        finderWindows = []
        resetPreview()
    }

    func dismiss() {
        if !busy { panel?.close() }
    }

    func isFavorite(_ url: URL) -> Bool {
        favorites.contains { $0.path == url.path }
    }

    func toggleFavorite(_ url: URL) {
        if isFavorite(url) {
            favorites.removeAll { $0.path == url.path }
        } else {
            favorites.insert(url, at: 0)
        }
        defaults.set(favorites.map(\.path), forKey: Self.favoritesKey)
    }

    private func remember(_ url: URL) {
        recent = [url] + recent.filter { $0.path != url.path }.prefix(7)
        defaults.set(recent.map(\.path), forKey: Self.recentKey)
    }

    func clearRecent() {
        recent = []
        defaults.removeObject(forKey: Self.recentKey)
    }

    func browse(addFavorite: Bool) {
        guard let panel, !busy else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = false
        picker.prompt = addFavorite ? "收藏" : "选择"
        picker.beginSheetModal(for: panel) { [weak self] response in
            guard let self, response == .OK, let url = picker.url else { return }
            if addFavorite {
                query = ""
                if !isFavorite(url) { toggleFavorite(url) }
            } else {
                choose(url)
            }
        }
    }

    func choose(_ directory: URL) {
        guard !busy else { return }
        error = nil
        busy = true
        Task { [sources, mode] in
            defer { busy = false }
            do {
                if mode == .open {
                    // Never launch a file or application that replaced a saved folder.
                    let valid = await Task.detached {
                        let values = try? directory.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                        return values?.isDirectory == true && values?.isPackage != true
                    }.value
                    guard valid, NSWorkspace.shared.open(directory) else {
                        error = "无法打开「\(directory.lastPathComponent)」，请检查目录是否存在。"
                        return
                    }
                    remember(directory)
                    panel?.close()
                    return
                }
                let operation: FileTransfer.Operation = mode == .move ? .move : .copy
                preview = try await Task.detached(priority: .userInitiated) {
                    try FileTransfer.preview(sources: sources, to: directory, operation: operation)
                }.value
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func resetPreview() {
        preview = nil
        report = nil
        error = nil
        undoing = false
    }

    func previewUndo() {
        guard let lastMove, !busy else { return }
        report = nil
        error = nil
        preview = lastMove
        undoing = true
    }

    func confirm() {
        guard !busy, report == nil, let preview else { return }
        busy = true
        Task {
            let result = await Task.detached(priority: .userInitiated) { FileTransfer.execute(preview) }.value
            if preview.operation == .move {
                if undoing {
                    lastMove = result.retry
                } else if let undo = result.undo {
                    lastMove = undo
                }
                if !result.completed.isEmpty {
                    onMoved?(Dictionary(uniqueKeysWithValues: result.completed.map { ($0.source, $0.destination) }))
                }
            }
            if !undoing, let item = result.completed.first {
                remember(item.destination.deletingLastPathComponent())
            }
            report = result
            busy = false
        }
    }

    /// One structured list per invocation. Do not start a watcher or request
    /// Automation access just to fill the optional Finder section.
    private nonisolated static func windowFolders() -> [URL] {
        guard LiveFinderSelectionResolver.isFinderAutomationAuthorizedWithoutPrompting() else { return [] }
        let script = NSAppleScript(source: """
            with timeout of 3 seconds
                tell application "Finder"
                    set paths to {}
                    repeat with w in Finder windows
                        try
                            set end of paths to POSIX path of ((target of w) as alias)
                        end try
                    end repeat
                    return paths
                end tell
            end timeout
            """)
        var error: NSDictionary?
        guard let list = script?.executeAndReturnError(&error), error == nil, list.numberOfItems > 0 else { return [] }
        return (1...list.numberOfItems).compactMap { index in
            guard let path = list.atIndex(index)?.stringValue, path.hasPrefix("/") else { return nil }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }
}
