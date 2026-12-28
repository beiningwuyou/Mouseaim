import AppKit
import MacMouseCore

extension AppState {
    func wireQuickTools() {
        ai.openSettings = { [weak self] section in
            self?.selectSection(section)
            self?.onRequireMainWindowForSheet?()
        }

        let feedback: (String) -> Void = { [weak self] in self?.notice.show($0) }
        shortcutLibrary.onFeedback = feedback
        clipboardHistory.onFeedback = feedback
        clipboardHistory.onEnableRequested = { [weak self] in
            guard let self, self.requireEnhancements() else { return }
            self.config.preferences.clipboardHistoryEnabled = true
            self.persistConfig()
        }
        eventTapController.onPanelOpened = { [weak self] in self?.ai.prepareOrganizer() }
    }

    func syncQuickTools() {
        syncBasket()
        guard monitorRuntime else { return }
        clipboardHistory.setEnabled(config.preferences.enabled && config.preferences.clipboardHistoryEnabled)
        if !config.preferences.enabled { recorder.stop() }
    }

    func refreshShortcutLibrary() {
        if monitorRuntime { shortcutLibrary.refresh() }
    }

    func performQuickTool(_ id: String, origin: QuickActionOrigin? = nil) {
        if let tool = CaptureTool(rawValue: id) {
            performCapture(tool, origin: origin)
            return
        }
        switch id {
        case "fileBasket":
            if basketAvailable { fileBasket.show() }
            else { notice.show("请先恢复增强并启用「中转站」。") }
        case "favorites":
            destinations.show(sources: [], mode: .open)
        case "organize", "quickSkills":
            guard origin?.isCurrent != false else { return }
            if id == "organize" { ai.organizeSelection() }
            else { quickSkillMenu.present(ai, origin: origin) }
        case "ai":
            ai.show()
        case "clipboard":
            guard requireEnhancements() else { return }
            clipboardHistory.show()
        case "commands":
            shortcutLibrary.showMenu()
        case let action where ["translatePage", "browserExtensions"].contains(action) || BrowserTool(id: action) != nil:
            performBrowserTool(action, origin: origin)
        default:
            break
        }
    }

    private func requireEnhancements() -> Bool {
        if config.preferences.enabled { return true }
        notice.show("请先恢复 Mouseaim 增强。")
        return false
    }

    private func performBrowserTool(_ id: String, origin: QuickActionOrigin?) {
        guard let target = origin ?? .current, target.isCurrent,
              BrowserFamily.match(NSWorkspace.shared.frontmostApplication?.bundleIdentifier) != nil else {
            notice.show("请先切回浏览器窗口。")
            return
        }
        if let stroke = config.browserShortcut(id, in: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) {
            SystemActionExecutor.postKeyStroke(stroke)
            return
        }
        Task { [weak self] in
            let success = await BrowserToolbar.press(id, pid: target.frontPID)
            guard !success, target.isCurrent else { return }
            self?.notice.show(id == "translatePage"
                ? "当前浏览器未提供网页翻译，可在工具栏选择翻译扩展。"
                : "未找到扩展按钮。请先在当前窗口固定扩展。")
        }
    }
}
