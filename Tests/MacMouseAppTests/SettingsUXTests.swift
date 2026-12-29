import Foundation
import MacMouseCore
import XCTest
@testable import MacMouseApp

final class SettingsUXTests: XCTestCase {
    @MainActor
    func testOnDemandHelpMatchesEveryPaneAndUsesCurrentGestureSettings() {
        for section in SettingsSection.allCases {
            for button in MouseButtonID.allCases {
                let tips = SettingsHelp(section: section, button: button, config: .default).tips
                XCTAssertTrue((1...3).contains(tips.count), section.title)
                XCTAssertEqual(Set(tips.map(\.title)).count, tips.count)
                XCTAssertTrue(tips.allSatisfy { !$0.title.isEmpty && !$0.detail.isEmpty })
            }
        }
        var config = MacMouseConfiguration.default
        config.preferences.holdDelayMs = 250
        config.preferences.fileBasketEnabled = false
        let right = SettingsHelp(section: .keys, button: .right, config: config).tips
        XCTAssertTrue(right.contains { $0.detail.contains("250 毫秒") })
        XCTAssertTrue(right.contains { $0.detail.contains("双指辅助点按") })
        XCTAssertTrue(right.contains { $0.detail.contains("打开开关") })
        let capture = SettingsHelp(section: .capture, button: .right, config: config).tips
        let release = capture.first { $0.title == "松开后直接截图" }
        XCTAssertTrue(release?.detail.contains("鼠标和触控板") == true)
        XCTAssertTrue(release?.detail.contains("先编辑再复制") == true)
        config.keys[.middle]?.hold = "none"
        XCTAssertFalse(SettingsHelp(section: .keys, button: .middle, config: config).tips.contains { $0.title.contains("长按") })
        config.keys[.middle]?.holdUp = "copy"
        let swipe = SettingsHelp(section: .keys, button: .middle, config: config).tips
        XCTAssertTrue(swipe.contains { $0.title == "长按后上滑" && $0.detail.contains("250 毫秒") })
    }

    func testSidebarAndViewMenuExposeEveryPaneExactlyOnce() {
        let groups = SettingsSection.groups
        XCTAssertEqual(Set(groups.map(\.title)).count, groups.count)
        XCTAssertTrue(groups.allSatisfy { !$0.title.isEmpty && !$0.panes.isEmpty })
        XCTAssertEqual(groups.map(\.panes), [
            [.keys, .scroll, .panel, .rules],
            [.menu, .basket, .clipboard, .phrases, .capture, .recording],
            [.aiServices, .skills],
            [.library, .privacy, .general]
        ])
        let order = SettingsSection.navigationOrder
        XCTAssertEqual(order, groups.flatMap(\.panes))
        XCTAssertEqual(Set(order), Set(SettingsSection.allCases))
        XCTAssertEqual(order.count, SettingsSection.allCases.count)
    }

    @MainActor
    func testSettingsDescribeMouseActionsWithoutKeyboardBindings() {
        for section in SettingsSection.allCases {
            for button in MouseButtonID.allCases {
                let tips = SettingsHelp(section: section, button: button, config: .default).tips
                for tip in tips {
                    for token in ["快捷键", "⌘", "⇧", "Shift", "Esc", "键盘"] {
                        XCTAssertFalse((tip.title + tip.detail).contains(token), section.title)
                    }
                }
            }
        }
        XCTAssertTrue(SettingsSection.results(for: "快捷键").isEmpty)
        XCTAssertEqual(SettingsSection.results(for: "滚轮缩放").map(\.section), [.capture])
        XCTAssertEqual(SettingsSection.results(for: "恢复原始大小").map(\.section), [.capture])
        XCTAssertEqual(SettingsSection.results(for: "贴图动作").map(\.section), [.panel])
        let tips = SettingsHelp(section: .capture, button: .right, config: .default).tips
        XCTAssertTrue(tips.contains { $0.detail.contains("右击贴图") && $0.detail.contains("恢复原始大小") })
    }

    @MainActor
    func testPinInstructionsFollowTheConfiguredMouseLayout() {
        var config = MacMouseConfiguration.default
        XCTAssertTrue(SettingsHelp.pinInstruction(for: config).contains("圆盘下方"))
        config.keys[.middle]?.holdUp = "pinClipboard"
        XCTAssertTrue(SettingsHelp.pinInstruction(for: config).contains("圆盘上"))
        config.keys[.middle]?.hold = "none"
        XCTAssertFalse(SettingsHelp.pinInstruction(for: config).contains("按住中键"))
        config.usesAppPanels = true
        XCTAssertTrue(SettingsHelp.pinInstruction(for: config).contains("分应用"))
    }

    func testSearchRanksTitlesAheadOfTopicsAndDeduplicatesSections() {
        let results = SettingsSection.results(for: "  右键\n")
        XCTAssertEqual(results.map(\.section), [.menu, .keys, .basket])
        XCTAssertNil(results.first?.context)
        XCTAssertEqual(results.last?.context, "双击右键")
        XCTAssertEqual(SettingsSection.results(for: "录屏").map(\.section), [.recording])
        XCTAssertEqual(SettingsSection.results(for: "剪贴板").map(\.section), [.clipboard])
        XCTAssertTrue(SettingsSection.results(for: "\t\n ").isEmpty)
        XCTAssertTrue(SettingsSection.results(for: "Option 点按").isEmpty)
        XCTAssertTrue(SettingsSection.results(for: "不存在的设置项").isEmpty)
    }

    func testSearchFindsActionsByCommonTermsAndIgnoresLatinCase() {
        let action = ActionCatalog.descriptor(for: "phrases", customActions: [:])
        for term in ["常用语", "常用 Prompt", "prompt"] {
            XCTAssertTrue(action.matchesActionSearch(term))
            XCTAssertEqual(SettingsSection.results(for: term).first?.section, .phrases)
        }
        let queries: [(String, SettingsSection)] = [
            ("finder", .menu), ("oCr", .panel), ("复制路径", .basket), ("文字存档", .clipboard),
            ("截屏", .capture), ("视频存档", .recording), ("辅助功能", .general), ("提示词", .skills),
            ("常用文本", .phrases), ("系统操作", .skills), ("本机处理", .skills),
            ("触控板", .general), ("双指长按", .general), ("三指长按", .general),
            ("触控板双指", .general), ("辅助点按", .general), ("多台鼠标", .general),
            ("长按后上滑", .keys), ("向上滑", .keys), ("中键上滑", .keys),
            ("外接鼠标", .general), ("按键映射", .general)
        ]
        for (query, pane) in queries {
            let result = SettingsSection.results(for: query).first
            XCTAssertEqual(result?.section, pane, query)
            XCTAssertNotNil(result?.context, query)
        }
    }

    // Use a unique defaults domain and redirect all potential archive writes into the fixture.
    @MainActor
    private func withSettings(_ test: (URL, UserDefaults) throws -> Void) throws {
        let suite = "local.macmouse.settings-tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(root.appendingPathComponent("archive", isDirectory: true), forKey: "capture.directory")
        try test(root.appendingPathComponent("support", isDirectory: true), defaults)
    }

    @MainActor
    private func openArchive(_ support: URL, _ defaults: UserDefaults) throws -> CaptureArchive {
        let archive = CaptureArchive(support: support, defaults: defaults)
        let expected = support.deletingLastPathComponent().appendingPathComponent("archive", isDirectory: true)
        guard archive.root.standardizedFileURL.path == expected.standardizedFileURL.path else {
            throw CocoaError(.fileWriteNoPermission)
        }
        return archive
    }

    @MainActor
    func testFreshInstallDoesNotWriteTextUntilOptIn() async throws {
        try withSettings { support, defaults in
            let archive = try openArchive(support, defaults)
            XCTAssertEqual(archive.behavior, .offer)
            XCTAssertFalse(archive.archiveText)
            archive.saveText("未授权存档的测试文字")
            archive.flush()
            XCTAssertFalse(FileManager.default.fileExists(atPath: archive.directory(.text).path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: support.path))
        }
    }

    @MainActor
    func testExplicitTextArchivePreferenceSurvivesWithoutLedger() async throws {
        try withSettings { support, defaults in
            for value in [true, false] {
                defaults.set(value, forKey: "capture.text")
                XCTAssertEqual(try openArchive(support, defaults).archiveText, value)
            }
        }
    }

    @MainActor
    func testExistingTextArchiveIsRecognizedButDoesNotOverrideOptOut() async throws {
        try withSettings { support, defaults in
            let original = try openArchive(support, defaults)
            original.archiveText = true
            original.saveText("仅供测试的旧版文字存档")
            original.flush()
            let ledger = support.appendingPathComponent("recent-text-files.json")
            XCTAssertTrue(FileManager.default.fileExists(atPath: ledger.path))
            defaults.removeObject(forKey: "capture.text")

            let migrated = try openArchive(support, defaults)
            XCTAssertTrue(migrated.archiveText)
            migrated.archiveText = false
            let reopened = try openArchive(support, defaults)
            XCTAssertFalse(reopened.archiveText)
            reopened.saveText("关闭存档后复制的文字")
            reopened.flush()
            let files = try FileManager.default.contentsOfDirectory(at: reopened.directory(.text), includingPropertiesForKeys: nil)
            XCTAssertEqual(files.count, 1)
            XCTAssertEqual(try String(contentsOf: XCTUnwrap(files.first), encoding: .utf8), "仅供测试的旧版文字存档")
        }
    }

    @MainActor
    func testLocalNavigationDataIncludesNewPanesAndNestedSelections() async throws {
        try withSettings { _, defaults in
            for pane in SettingsSection.allCases {
                let location = SettingsLocation(section: pane, button: .back, scene: .folder, context: .browser, slot: 2)
                defaults.set(try JSONEncoder().encode(location), forKey: SettingsLocation.key)
                let data = try XCTUnwrap(defaults.data(forKey: SettingsLocation.key))
                let saved = try JSONDecoder().decode(SettingsLocation.self, from: data)
                XCTAssertEqual(saved.section, pane)
                XCTAssertEqual(saved.button, .back)
                XCTAssertEqual(saved.scene, .folder)
                XCTAssertEqual(saved.context, .browser)
                XCTAssertEqual(saved.slot, 2)
            }
        }
    }
}

extension SettingsUXTests {
    @MainActor
    func testPanelTriggerShowsConfiguredInputsAndSharedDelay() async throws {
        try withSettings { directory, defaults in
            let state = AppState(configStore: ConfigStore(baseDirectory: directory), allowEventTap: false,
                                 startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            let panel = RadialPanelView(appState: state)
            state.config.preferences.holdDelayMs = 450
            XCTAssertEqual(panel.triggerTitle, "中键或三指长按 · 450 ms")
            state.config.preferences.trackpadPanelEnabled = false
            XCTAssertEqual(panel.triggerTitle, "长按中键 · 450 ms")
            state.config.keys[.middle]?.hold = "clipboard"
            XCTAssertNil(panel.triggerTitle)
            state.config.preferences.trackpadPanelEnabled = true
            state.config.preferences.holdDelayMs = 600
            XCTAssertEqual(panel.triggerTitle, "三指长按 · 600 ms")
        }
    }

    @MainActor
    func testAIChoosesSettingsSectionBeforeRequestingWindow() async throws {
        try withSettings { directory, defaults in
            let store = ConfigStore(baseDirectory: directory)
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            var requests: [SettingsSection] = []
            state.onRequireMainWindowForSheet = { [unowned state] in requests.append(state.selectedSection) }

            state.ai.visitSettings(.aiServices, preserving: AISession())
            state.ai.openSettings?(.skills)

            XCTAssertEqual(requests, [.aiServices, .skills])
            let reopened = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { reopened.shutdown() }
            XCTAssertEqual(reopened.selectedSection, .skills)
        }
    }

    @MainActor
    func testClipboardEnableRequestPersistsWithoutStartingPreviewMonitor() async throws {
        try withSettings { directory, defaults in
            let store = ConfigStore(baseDirectory: directory)
            var config = MacMouseConfiguration.default
            config.preferences.clipboardHistoryEnabled = false
            try store.save(config)
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }

            state.clipboardHistory.onEnableRequested?()

            config.preferences.clipboardHistoryEnabled = true
            XCTAssertEqual(state.config, config)
            XCTAssertEqual(store.load(), config)
            XCTAssertFalse(state.clipboardHistory.enabled)
        }
    }

    @MainActor
    func testSelectionRestoresWithoutChangingPortableSettings() async throws {
        try withSettings { directory, defaults in
            let store = ConfigStore(baseDirectory: directory)
            var legacy = MacMouseConfiguration.default
            legacy.preferences.lastSection = .menu
            try store.save(legacy)
            let bytes = try Data(contentsOf: store.configFileURL)
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            XCTAssertEqual(state.selectedSection, .menu)
            state.selectedButton = .front
            state.selectedScene = .space
            state.selectedSlot = 3
            state.selectSection(.recording)
            let reopened = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { reopened.shutdown() }
            XCTAssertEqual(reopened.selectedSection, .recording)
            XCTAssertEqual(reopened.selectedButton, .front)
            XCTAssertEqual(reopened.selectedScene, .space)
            XCTAssertEqual(reopened.selectedSlot, 3)
            XCTAssertEqual(try Data(contentsOf: store.configFileURL), bytes)
        }
    }

    @MainActor
    func testTemporaryPauseSurvivesEditsAndGlobalPauseNeedsConfirmation() async throws {
        try withSettings { directory, defaults in
            let store = ConfigStore(baseDirectory: directory)
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            let before = state.config
            let basket = state.basketAvailable
            state.toggleMousePause()
            XCTAssertTrue(state.mousePaused)
            XCTAssertEqual(state.config, before)
            XCTAssertEqual(state.basketAvailable, basket)
            state.config.preferences.reverseScroll.toggle()
            state.persistConfig()
            XCTAssertTrue(state.mousePaused)
            XCTAssertTrue(store.load().preferences.enabled)
            state.requestGlobalToggle()
            XCTAssertTrue(state.confirmingPause)
            XCTAssertTrue(state.config.preferences.enabled)
            state.confirmingPause = false
            state.toggleEnabled()
            XCTAssertFalse(state.mousePaused)
            XCTAssertFalse(store.load().preferences.enabled)
            XCTAssertFalse(state.basketAvailable)
            state.requestGlobalToggle()
            XCTAssertTrue(store.load().preferences.enabled)
            XCTAssertFalse(state.confirmingPause)
        }
    }

    @MainActor
    func testUndoRestoresSideClickAndKeepsIndependentPreferences() async throws {
        try withSettings { directory, defaults in
            let store = ConfigStore(baseDirectory: directory)
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            let before = state.config
            state.config.keys[.back]?.click = "copy"
            state.config.preferences.doubleRightClickToCollect.toggle()
            state.persistConfig(toast: "已更改", undoableBinding: true)
            XCTAssertTrue(state.canUndoBinding)
            state.config.preferences.reverseScroll.toggle()
            state.persistConfig()
            state.undoBindingChange()
            let saved = store.load()
            XCTAssertEqual(saved.keys, before.keys)
            XCTAssertNotEqual(saved.preferences.doubleRightClickToCollect, before.preferences.doubleRightClickToCollect)
            XCTAssertNotEqual(saved.preferences.reverseScroll, before.preferences.reverseScroll)
            XCTAssertFalse(state.canUndoBinding)
            state.config.keys[.front]?.click = "paste"
            state.persistConfig(toast: "已导入配置")
            XCTAssertFalse(state.canUndoBinding)
        }
    }

    @MainActor
    func testReplacingToastInvalidatesUndoWithoutRevertingKeys() async throws {
        try withSettings { directory, defaults in
            let store = ConfigStore(baseDirectory: directory)
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            state.swapSideButtons()
            XCTAssertTrue(state.canUndoBinding)
            let swapped = state.config.keys
            state.showToast("已刷新")
            XCTAssertFalse(state.canUndoBinding)
            state.undoBindingChange()
            XCTAssertEqual(store.load().keys, swapped)
            XCTAssertEqual(state.toastMessage, "已刷新")
        }
    }

    @MainActor
    func testMiddleChoicesAreIndependentAndSupportReassignment() async throws {
        let targets = MouseBindingTarget.allCases.filter { $0.button == .middle }
        XCTAssertEqual(targets, [.middleClick, .middleHold, .middleUp, .middleLeft, .middleRight])
        XCTAssertEqual(targets.map { $0.actionID(in: .default) }, ["native", "panel", "none", "prev", "next"])
        for target in targets {
            let options = target.choices(in: .default)
            XCTAssertEqual(options.count, Set(options).count)
            XCTAssertTrue(options.contains("none") && options.contains("clipboard"))
            XCTAssertEqual(options.contains("native"), target == .middleClick)
            XCTAssertEqual(options.contains("panel"), target == .middleHold)
            XCTAssertTrue(Set(options).isDisjoint(with: ["pan", "spaces", "dirs", "region"]))
        }
        try withSettings { directory, defaults in
            let store = ConfigStore(baseDirectory: directory)
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            state.selectedSection = .keys
            state.selectedButton = .middle
            let custom = CustomAction(id: "user-build", name: "构建", type: .appleShortcut, target: "构建")
            state.config.customActions[custom.id] = custom
            state.config.keys[.middle]?.desktopSpeed = 140
            MouseBindingTarget.middleClick.assign("copy", to: state)
            MouseBindingTarget.middleHold.assign("clipboard", to: state)
            MouseBindingTarget.middleUp.assign("pinClipboard", to: state)
            MouseBindingTarget.middleLeft.assign("paste", to: state)
            XCTAssertTrue(state.config.binding(for: .middle).usesDesktopSwipe)
            MouseBindingTarget.middleRight.assign(custom.id, to: state)
            let saved = store.load()
            XCTAssertEqual(targets.map { $0.actionID(in: saved) }, ["copy", "clipboard", "pinClipboard", "paste", custom.id])
            XCTAssertEqual(MouseBindingTarget.middleUp.choices(in: saved).first, "pinClipboard")
            XCTAssertEqual(MouseBindingTarget.middleLeft.choices(in: saved).first, "paste")
            XCTAssertNil(saved.panelTriggerButton)
            XCTAssertFalse(saved.binding(for: .middle).usesDesktopSwipe)
            XCTAssertEqual(saved.binding(for: .middle).desktopSpeed, 140)
            let imported = try store.importJSONData(store.exportJSONData(for: saved))
            XCTAssertEqual(imported.keys, saved.keys)
            state.undoBindingChange()
            XCTAssertEqual(targets.map { $0.actionID(in: store.load()) }, ["copy", "clipboard", "pinClipboard", "paste", "next"])
            state.resetCurrentSection()
            XCTAssertEqual(store.load().keys, MacMouseConfiguration.default.keys)
            XCTAssertEqual(state.config.customActions[custom.id], custom)
            state.undoBindingChange()
            XCTAssertEqual(store.load().binding(for: .middle).desktopSpeed, 140)
            XCTAssertEqual(store.load().binding(for: .middle).holdUp, "pinClipboard")
        }
    }

    @MainActor
    func testMiddleUpInheritsPanelUntilCustomizedAndCanRevert() throws {
        try withSettings { directory, defaults in
            let store = ConfigStore(baseDirectory: directory)
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            let up = MouseBindingTarget.middleUp
            let original = state.config.panelLayout(for: .global)
            XCTAssertEqual(up.actionTitle(in: state.config), "沿用圆盘顶部")
            let custom = CustomAction(id: "user-build", name: "构建", type: .appleShortcut, target: "构建")
            state.config.customActions[custom.id] = custom
            XCTAssertTrue(up.choices(in: state.config).contains(custom.id))
            up.assign(custom.id, to: state)
            XCTAssertEqual(up.actionTitle(in: store.load()), "构建")
            XCTAssertEqual(store.load().middleHoldLayout(for: .global).slots.first, custom.id)
            XCTAssertEqual(store.load().panelLayout(for: .global), original)
            up.assign("none", to: state)
            XCTAssertEqual(store.load().middleHoldLayout(for: .global), original)
            state.undoBindingChange()
            XCTAssertEqual(up.actionID(in: store.load()), custom.id)
            MouseBindingTarget.middleHold.assign("none", to: state)
            up.assign("none", to: state)
            XCTAssertNil(up.unassignedTitle(in: state.config))
            XCTAssertEqual(up.actionTitle(in: state.config), "未分配")
        }
    }

    @MainActor
    func testFailedBindingSaveClearsUndoAndRetryRestoresLastSuccessfulBindings() async throws {
        try withSettings { directory, defaults in
            let store = ConfigStore(baseDirectory: directory)
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            state.swapSideButtons()
            XCTAssertTrue(state.canUndoBinding)
            let saved = store.load().keys
            try FileManager.default.removeItem(at: store.configFileURL)
            try FileManager.default.createDirectory(at: store.configFileURL, withIntermediateDirectories: false)
            state.config.keys[.back]?.click = "copy"
            state.persistConfig(toast: "已更改", undoableBinding: true)
            XCTAssertTrue(state.saveFailed)
            XCTAssertFalse(state.canUndoBinding)
            XCTAssertNil(state.toastMessage)

            try FileManager.default.removeItem(at: store.configFileURL)
            state.persistConfig(toast: "已更改", undoableBinding: true)
            XCTAssertEqual(store.load().binding(for: .back).click, "copy")
            XCTAssertTrue(state.canUndoBinding)
            state.undoBindingChange()
            XCTAssertEqual(store.load().keys, saved)
        }
    }

    @MainActor
    func testPanelResetKeepsOtherAppsAndSeparatesSharedTools() async throws {
        try withSettings { directory, defaults in
            let store = ConfigStore(baseDirectory: directory)
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            state.selectedSection = .panel
            state.selectedContext = .browser
            state.config.usesAppPanels = true
            state.config.assignPanelAction("copy", to: 0, for: .browser)
            state.config.assignPanelAction("paste", to: 0, for: .finder)
            state.config.sharedTools = ["clipboard"]
            state.config.browserTools = ["url"]
            state.config.browserShortcuts = ["com.apple.Safari": ["translatePage": "⌘T"]]

            state.resetCurrentSection()
            let perApp = store.load()
            XCTAssertEqual(perApp.wheelSlots(for: .browser), MacMouseConfiguration.default.wheelSlots(for: .browser))
            XCTAssertEqual(perApp.wheelSlots(for: .finder).first, "paste")
            XCTAssertEqual(perApp.sharedTools, ["clipboard"])
            XCTAssertEqual(perApp.browserTools, ["url"])
            XCTAssertNotNil(perApp.browserShortcuts)

            state.config.usesAppPanels = false
            state.resetCurrentSection()
            let shared = store.load()
            XCTAssertEqual(shared.sharedTools, ActionCatalog.dailyToolIDs)
            XCTAssertNil(shared.browserTools)
            XCTAssertNil(shared.browserShortcuts)
            XCTAssertEqual(shared.wheels, perApp.wheels)
        }
    }

    @MainActor
    func testResetAllKeepsCurrentSectionAndResetsSelectionsAndSamples() async throws {
        try withSettings { directory, defaults in
            let store = ConfigStore(baseDirectory: directory)
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            state.selectedSection = .general
            state.selectedButton = .front
            state.selectedScene = .folder
            state.selectedContext = .browser
            state.selectedSlot = 2
            state.sampleFiles = ["edited.png"]
            state.undoSampleFiles = ["original.png"]
            state.swapSideButtons()

            state.resetAllSettings()
            XCTAssertEqual(store.load(), .default)
            XCTAssertFalse(state.canUndoBinding)
            XCTAssertEqual(state.selectedSection, .general)
            XCTAssertEqual(state.selectedButton, .back)
            XCTAssertEqual(state.selectedScene, .many)
            XCTAssertEqual(state.selectedContext, .finder)
            XCTAssertEqual(state.selectedSlot, 7)
            XCTAssertEqual(state.sampleFiles, MacMouseConfiguration.defaultSampleFiles)
            XCTAssertNil(state.undoSampleFiles)
        }
    }

    @MainActor
    func testFailedSaveLeavesSettingsAvailableForRetry() async throws {
        try withSettings { directory, defaults in
            let store = ConfigStore(baseDirectory: directory)
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            try store.ensureDirectories()
            try FileManager.default.createDirectory(at: store.configFileURL, withIntermediateDirectories: false)
            state.config.preferences.reverseScroll.toggle()
            state.persistConfig(toast: "已保存")
            XCTAssertTrue(state.saveFailed)
            XCTAssertNil(state.toastMessage)
            try FileManager.default.removeItem(at: store.configFileURL)
            state.persistConfig(toast: "已保存")
            XCTAssertFalse(state.saveFailed)
            XCTAssertEqual(store.load().preferences.reverseScroll, state.config.preferences.reverseScroll)
        }
    }
}
