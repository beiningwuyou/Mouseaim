import AppKit
import MacMouseCore

extension AppState {
    func wireQuickTools() {
        ai.openSettings = { [weak self] section in
            self?.selectSection(section)
            self?.onRequireMainWindowForSheet?()
        }

        let feedback: (String) -> Void = { [weak self] in self?.notice.show($0) }
        phrases.onFeedback = feedback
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
        if let tool = CaptureTool(rawValue: id == "screen" ? "snip" : id) {
            performCapture(tool, origin: origin)
            return
        }
        switch id {
        case "fileBasket":
            if basketAvailable { fileBasket.show() }
            else { notice.show("请先恢复增强并启用「中转站」。") }
        case "favorites":
            destinations.show(sources: [], mode: .open)
        case "organize":
            guard origin?.isCurrent != false else { return }
            ai.organizeSelection()
        case "phrases":
            guard origin?.isCurrent != false else { return }
            phrases.show(at: origin?.point)
        case "quickSkills", "localSkill":
            showQuickSkills(localOnly: id == "localSkill", origin: origin ?? .current)
        case "ai":
            ai.show()
        case "clipboard":
            guard requireEnhancements(), origin?.isCurrent != false else { return }
            clipboardHistory.show(at: origin?.point)
        case "paste":
            guard requireEnhancements(), let target = origin ?? .current, target.isCurrent else { return }
            if !BasketPaste.sendToFrontApplication(plainText: false, at: target.point, pid: target.frontPID) {
                notice.show("请在输入框中打开快捷面板，或在目标位置右键选择「粘贴」。")
            }
        case "pinClipboard":
            guard requireEnhancements() else { return }
            clipboardHistory.pinCurrentImage()
        case "commands":
            shortcutLibrary.showMenu()
        case let action where ["translatePage", "browserExtensions"].contains(action) || BrowserTool(id: action) != nil:
            performBrowserTool(action, origin: origin)
        default:
            break
        }
    }

    private func showQuickSkills(localOnly: Bool, origin: QuickActionOrigin?) {
        guard origin?.isCurrent != false else { return }
        if localOnly, let pinned = ai.settings.pinnedLocalSkill {
            ai.runQuickSkill(pinned.id)
            return
        }
        // NSMenu runs a nested event loop. Recheck both the target and the chosen action.
        let original = config
        guard let choice = quickSkillMenu.present(settings: ai.settings, config: original, localOnly: localOnly),
              origin?.isCurrent != false else { return }
        switch choice {
        case .aiPanel: ai.show()
        case .customize:
            if localOnly { ai.skillCategory = .local }
            ai.openSettings?(.skills)
        case .skill(let skill):
            guard ai.quickSkills.contains(skill) else { return }
            ai.runQuickSkill(skill.id)
        case .system(let id):
            guard config.systemSkillIDs.contains(id), config.customActions[id] == original.customActions[id] else { return }
            SystemActionExecutor.execute(actionID: id, config: config) { action in
                self.performQuickTool(action, origin: origin)
            }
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
        Task { [weak self] in
            let success = await BrowserToolbar.press(id, pid: target.frontPID)
            guard !success, target.isCurrent else { return }
            self?.notice.show(id == "translatePage"
                ? "当前浏览器未提供网页翻译，可在工具栏选择翻译扩展。"
                : "未找到扩展按钮。请先在当前窗口固定扩展。")
        }
    }
}
