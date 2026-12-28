import AppKit
import MacMouseCore

@MainActor
public final class StatusBarController: NSObject {
    private var statusItem: NSStatusItem?
    private var stopItem: NSStatusItem?
    private weak var appState: AppState?
    private let onShowSettings: () -> Void
    private let onOpenRealFileTools: () -> Void
    private let onQuit: () -> Void

    public init(
        appState: AppState,
        onShowSettings: @escaping () -> Void,
        onOpenRealFileTools: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.appState = appState
        self.onShowSettings = onShowSettings
        self.onOpenRealFileTools = onOpenRealFileTools
        self.onQuit = onQuit
        super.init()
    }

    public func install() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let mark = Bundle.main.url(forResource: "MouseaimMenuTemplate", withExtension: "svg")
                .flatMap { NSImage(contentsOf: $0) }
                ?? NSImage(systemSymbolName: "cursorarrow.click", accessibilityDescription: "Mouseaim")
            mark?.isTemplate = true
            mark?.accessibilityDescription = "Mouseaim"
            button.image = mark
        }
        statusItem = item
        rebuildMenu()
    }

    public func rebuildMenu() {
        guard let item = statusItem, let appState else { return }
        if appState.isRecording && stopItem == nil {
            let stop = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            stop.button?.image = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "停止 Mouseaim 录屏")
            stop.button?.contentTintColor = .systemRed
            stop.button?.toolTip = "停止录屏并保存"
            stop.button?.target = self
            stop.button?.action = #selector(stopRecording)
            stopItem = stop
        } else if !appState.isRecording, let stopItem {
            NSStatusBar.system.removeStatusItem(stopItem)
            self.stopItem = nil
        }
        let menu = NSMenu()

        let statusTitle = "Mouseaim · \(appState.enhancementSummary)"
        let header = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let deviceText = appState.primaryDevice.map { "\($0.productName) · \($0.transport.rawValue)" } ?? "未连接鼠标"
        let deviceItem = NSMenuItem(title: deviceText, action: nil, keyEquivalent: "")
        deviceItem.isEnabled = false
        menu.addItem(deviceItem)

        menu.addItem(.separator())
        for id in ActionCatalog.dailyToolIDs {
            let descriptor = ActionCatalog.descriptor(for: id, customActions: [:])
            let stop = id == "fullRecord" && appState.isRecording
            let row = menu.addItem(withTitle: stop ? "停止录屏并保存" : descriptor.title,
                                   action: #selector(quickTool(_:)), keyEquivalent: "")
            row.representedObject = id
            row.image = NSImage(systemSymbolName: stop ? "stop.circle.fill" : descriptor.symbolName,
                                accessibilityDescription: nil)
            row.target = self
        }
        if appState.isRecording, appState.recorder.controls.canToggle {
            let paused = appState.recorder.controls.phase == .paused
            menu.addItem(withTitle: paused ? "继续录屏" : "暂停录屏",
                         action: #selector(toggleRecordingPause), keyEquivalent: "").target = self
        }
        if appState.recorder.lastRecording != nil {
            menu.addItem(withTitle: "打开上次录屏", action: #selector(openRecording), keyEquivalent: "").target = self
            menu.addItem(withTitle: "将上次录屏转为 GIF", action: #selector(recordingGIF), keyEquivalent: "").target = self
            menu.addItem(withTitle: "在访达中显示上次录屏", action: #selector(revealRecording), keyEquivalent: "").target = self
            if appState.basketAvailable {
                menu.addItem(withTitle: "添加上次录屏至中转站", action: #selector(collectRecording), keyEquivalent: "").target = self
            }
        }
        let count = appState.screenshotPins.count
        let pins = NSMenu()
        pins.addItem(withTitle: "贴出剪贴板图片", action: #selector(pinClipboard), keyEquivalent: "").target = self
        pins.addItem(withTitle: "从图片文件贴图…", action: #selector(pinFiles), keyEquivalent: "").target = self
        if count > 0 {
            pins.addItem(.separator())
            pins.addItem(withTitle: "总览 \(count) 张贴图", action: #selector(overview), keyEquivalent: "").target = self
            pins.addItem(withTitle: "多选与分享…", action: #selector(selectPins), keyEquivalent: "").target = self
        }
        let row = menu.addItem(withTitle: "桌面贴图", action: nil, keyEquivalent: "")
        row.image = NSImage(systemSymbolName: "pin", accessibilityDescription: nil)
        row.submenu = pins
        menu.addItem(withTitle: "打开本地存档", action: #selector(openArchive), keyEquivalent: "").target = self
        menu.addItem(.separator())

        if appState.config.preferences.enabled {
            let mouse = appState.mousePaused ? "恢复鼠标与触控板" : "暂停鼠标与触控板"
            menu.addItem(withTitle: mouse, action: #selector(toggleMouse), keyEquivalent: "p").target = self
        }
        let toggleTitle = appState.config.preferences.enabled ? "暂停全部增强…" : "恢复全部增强"
        let toggleItem = NSMenuItem(title: toggleTitle, action: #selector(toggleEnabled),
                                    keyEquivalent: appState.config.preferences.enabled ? "" : "p")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let openItem = NSMenuItem(title: "Mouseaim 设置…", action: #selector(openSettings), keyEquivalent: ",")
        openItem.target = self
        menu.addItem(openItem)

        let filesItem = NSMenuItem(title: "访达文件工具…", action: #selector(openFileTools), keyEquivalent: "")
        filesItem.target = self
        menu.addItem(filesItem)
        for id in appState.basketAvailable ? ["fileBasket", "favorites"] : ["favorites"] {
            let item = ActionCatalog.descriptor(for: id, customActions: [:])
            let row = menu.addItem(withTitle: item.title, action: #selector(quickTool(_:)), keyEquivalent: "")
            row.representedObject = id
            row.image = NSImage(systemSymbolName: item.symbolName, accessibilityDescription: nil)
            row.target = self
        }

        menu.addItem(.separator())

        let accessItem = NSMenuItem(
            title: "辅助功能 · \(appState.mouseAccess.label)…",
            action: #selector(openAccessibilitySettings),
            keyEquivalent: ""
        )
        accessItem.target = self
        menu.addItem(accessItem)

        let extLabel = "访达扩展 · \(appState.finderExtensionSummary)…"
        let extItem = NSMenuItem(title: extLabel, action: #selector(openExtensionSettings), keyEquivalent: "")
        extItem.target = self
        menu.addItem(extItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 Mouseaim", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
    }

    @objc private func toggleMouse() { appState?.toggleMousePause() }

    @objc private func toggleEnabled() {
        guard let appState else { return }
        if appState.config.preferences.enabled { onShowSettings() }
        appState.requestGlobalToggle()
    }

    @objc private func stopRecording() { appState?.recorder.stop() }
    @objc private func toggleRecordingPause() { appState?.recorder.controls.togglePause?() }
    @objc private func openRecording() {
        if let url = appState?.recorder.lastRecording { appState?.recorder.open(url) }
    }
    @objc private func recordingGIF() {
        if let url = appState?.recorder.lastRecording { appState?.recorder.exportGIF(url) }
    }
    @objc private func collectRecording() {
        if let appState, appState.basketAvailable, let url = appState.recorder.lastRecording {
            appState.fileBasket.add([url])
        }
    }
    @objc private func pinClipboard() { appState?.clipboardHistory.pinCurrentImage() }
    @objc private func pinFiles() { appState?.screenshotPins.openImages() }
    @objc private func overview() { appState?.screenshotPins.showOverview() }
    @objc private func selectPins() { appState?.screenshotPins.showOverview(selection: []) }
    @objc private func openArchive() { appState?.archive.open() }
    @objc private func revealRecording() {
        if let url = appState?.recorder.lastRecording { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }
    @objc private func quickTool(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Task { @MainActor [weak self] in self?.appState?.performQuickTool(id) }
    }

    @objc private func openSettings() {
        onShowSettings()
    }

    @objc private func openFileTools() {
        onOpenRealFileTools()
    }

    @objc private func openAccessibilitySettings() {
        appState?.openAccessibilitySystemSettings()
    }

    @objc private func openExtensionSettings() {
        appState?.openExtensionSystemSettings()
    }

    @objc private func quitApp() {
        onQuit()
    }
}
