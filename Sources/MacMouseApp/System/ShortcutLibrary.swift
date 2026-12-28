import AppKit
import MacMouseCore
import SwiftUI

@MainActor
final class ShortcutLibrary: NSObject, ObservableObject {
    @Published private(set) var items: [AppleShortcut] = []
    @Published private(set) var loading = false
    @Published private(set) var failed = false
    @Published var query = "" {
        didSet { selectedID = nil }
    }
    @Published private(set) var selectedID: String?
    var onFeedback: ((String) -> Void)?
    private var panel: ShortcutListPanel?

    var results: [AppleShortcut] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return search.isEmpty ? items : items.filter { $0.name.localizedStandardContains(search) }
    }

    func refresh() {
        guard !loading else { return }
        loading = true
        selectedID = nil
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> [AppleShortcut]? in
                let command = Process()
                let pipe = Pipe()
                command.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                command.arguments = ["list", "--show-identifiers"]
                command.standardOutput = pipe
                command.standardError = FileHandle.nullDevice
                command.standardInput = FileHandle.nullDevice
                do {
                    try command.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    command.waitUntilExit()
                    guard command.terminationStatus == 0 else { return nil }
                    return AppleShortcut.parse(String(decoding: data, as: UTF8.self))
                } catch { return nil }
            }.value
            guard let self else { return }
            self.items = result ?? []
            self.failed = result == nil
            self.loading = false
        }
    }

    func showMenu() {
        // Snapshot the pointer when the wheel requests the panel, before loading the list.
        showMenu(at: NSEvent.mouseLocation)
    }

    func showMenu(at location: NSPoint) {
        // NSScreen and NSEvent both use global AppKit points. A cursor resting
        // on the topmost edge can lie just outside a half-open screen frame.
        let screens = NSScreen.screens
        let screen = screens.first { $0.frame.contains(location) }
            ?? screens.first { $0.frame.insetBy(dx: -0.5, dy: -0.5).contains(location) }
            ?? NSScreen.main
        guard let bounds = screen?.visibleFrame else { return }
        let frame = Self.panelFrame(at: location, in: bounds)
        dismiss()
        refresh()
        let panel = ShortcutListPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
        panel.library = self
        panel.title = "快捷指令"
        panel.identifier = NSUserInterfaceItemIdentifier("MacMouse.ShortcutList")
        panel.setAccessibilityIdentifier("MacMouse.ShortcutList")
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.isRestorable = false
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let hosting = NSHostingView(rootView: ShortcutListView(library: self))
        hosting.sizingOptions = []
        panel.contentView = hosting
        panel.setFrame(frame, display: false)
        self.panel = panel
        panel.presentPalette(takingFocus: true)
    }

    nonisolated static func panelFrame(at point: NSPoint, in visibleFrame: NSRect) -> NSRect {
        let bounds = visibleFrame.insetBy(dx: 12, dy: 12)
        let width = min(448, bounds.width)
        let height = min(456, bounds.height)
        // Open near the search field, keeping every edge inside the target display.
        let x = min(max(point.x - width / 2, bounds.minX), bounds.maxX - width)
        let y = min(max(point.y + 65 - height, bounds.minY), bounds.maxY - height)
        return NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height)
    }

    func dismiss() {
        guard let current = panel else { return }
        panel = nil
        current.library = nil
        current.orderOut(nil)
        current.contentView = nil
        query = ""
    }

    fileprivate func handleKey(_ event: NSEvent) -> Bool {
        if event.keyCode == 53 {
            dismiss()
            return true
        }
        guard [125, 126, 36, 76].contains(event.keyCode) else { return false }
        guard !loading, !failed else { return true }
        let rows = results
        guard !rows.isEmpty else { return true }
        let index = rows.firstIndex { $0.id == selectedID } ?? 0
        switch event.keyCode {
        case 125: selectedID = rows[min(rows.count - 1, index + 1)].id
        case 126: selectedID = rows[max(0, index - 1)].id
        default:
            if !event.isARepeat { runItem(rows[index]) }
        }
        return true
    }

    func runItem(_ item: AppleShortcut) {
        guard panel?.isKeyWindow == true, !loading, !failed, results.contains(item),
              UUID(uuidString: item.id) != nil else { return }
        dismiss()
        Self.run(item.id, onFailure: onFeedback)
    }

    @objc func openApp() {
        dismiss()
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts") else {
            onFeedback?("未找到系统「快捷指令」应用。")
            return
        }
        NSWorkspace.shared.openApplication(at: app, configuration: .init())
    }

    static func run(_ target: String, onFailure: ((String) -> Void)? = nil) {
        let name = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let command = Process()
        command.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        command.arguments = ["run", name]
        command.standardInput = FileHandle.nullDevice
        command.standardOutput = FileHandle.nullDevice
        command.standardError = FileHandle.nullDevice
        let feedback: @MainActor @Sendable () -> Void = {
            onFailure?("快捷指令未完成。请在「快捷指令」中检查授权和操作。")
        }
        command.terminationHandler = { process in
            if process.terminationStatus != 0 { Task { @MainActor in feedback() } }
        }
        do { try command.run() } catch { feedback() }
    }
}

private final class ShortcutListPanel: NSPanel {
    weak var library: ShortcutLibrary?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        library?.dismiss()
    }

    override func sendEvent(_ event: NSEvent) {
        // Preserve arrows, Return and Escape for an active input method.
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           (firstResponder as? NSTextView)?.hasMarkedText() != true,
           library?.handleKey(event) == true { return }
        super.sendEvent(event)
    }
}
