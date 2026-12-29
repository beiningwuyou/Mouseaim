import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

final class GuideAndDiagnosticTests: XCTestCase {
    @MainActor
    private func fixture(_ body: (ConfigStore, UserDefaults) throws -> Void) throws {
        let suite = "local.macmouse.guide-tests.\(UUID())"
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(root, forKey: "capture.directory")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try body(ConfigStore(baseDirectory: root), defaults)
    }

    @MainActor
    func testUpgradeOrPreviousUseSkipsFirstRunWithoutChangingSavedProfile() throws {
        try fixture { store, defaults in
            XCTAssertTrue(GuideLaunch.isNew(store: store, defaults: defaults))
            defaults.set(Data(), forKey: SettingsLocation.key)
            XCTAssertFalse(GuideLaunch.isNew(store: store, defaults: defaults))
            defaults.removeObject(forKey: SettingsLocation.key)
            var old = MacMouseConfiguration.default
            old.preferences.clipboardHistoryEnabled = true
            old.preferences.holdDelayMs = 500
            old.sharedTools = ["clipboard", "organize"]
            try store.save(old)
            XCTAssertFalse(GuideLaunch.isNew(store: store, defaults: defaults))
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            state.presentGuideIfNeeded()
            XCTAssertFalse(state.showingGuide)
            state.showingGuide = true
            state.completeGuide(device: .both, profile: .unchanged)
            state.guideDismissed()
            XCTAssertEqual(state.config, old)
            XCTAssertEqual(store.load(), old)
        }
    }

    @MainActor
    func testDismissingNewGuideDoesNotEnableClipboardOrRepeat() throws {
        try fixture { store, defaults in
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            XCTAssertFalse(state.config.preferences.clipboardHistoryEnabled)
            state.guidePending = true
            state.presentGuideIfNeeded()
            XCTAssertTrue(state.showingGuide)
            state.showingGuide = false
            state.guideDismissed()
            XCTAssertFalse(state.guidePending)
            XCTAssertFalse(store.load().preferences.clipboardHistoryEnabled)
            XCTAssertFalse(GuideLaunch.isNew(store: store, defaults: defaults))
            state.presentGuideIfNeeded()
            XCTAssertFalse(state.showingGuide)
        }
    }

    @MainActor
    func testClipboardRequiresOptInAfterResetOrUnreadableSettings() throws {
        try fixture { store, defaults in
            var existing = MacMouseConfiguration.default
            existing.preferences.clipboardHistoryEnabled = true
            try store.save(existing)
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            XCTAssertTrue(state.config.preferences.clipboardHistoryEnabled)
            state.resetAllSettings()
            XCTAssertFalse(store.load().preferences.clipboardHistoryEnabled)
            try Data("{".utf8).write(to: store.configFileURL)
            XCTAssertFalse(store.load().preferences.clipboardHistoryEnabled)
        }
    }

    @MainActor
    func testPresetsAreValidAndOnlyReplaceSharedLayout() throws {
        try fixture { store, defaults in
            let state = AppState(configStore: store, allowEventTap: false, startMonitors: false, preferences: defaults)
            defer { state.shutdown() }
            state.config.usesAppPanels = true
            state.config.assignPanelAction("clipboard", to: 0, for: .browser)
            state.config.keys[.front]?.click = "cut"
            let before = state.config
            for preset in GuideProfile.allCases {
                guard let tools = preset.tools else { continue }
                state.completeGuide(device: .pad, profile: preset)
                let observed = store.load()
                XCTAssertEqual(observed.sharedTools, tools)
                XCTAssertTrue(tools.contains("phrases"))
                XCTAssertTrue(tools.contains("quickSkills"))
                XCTAssertFalse(tools.contains("ai"))
                XCTAssertEqual(tools.count, Set(tools).count)
                XCTAssertFalse(observed.usesAppPanels)
                XCTAssertEqual(observed.keys, before.keys)
                XCTAssertEqual(observed.preferences, before.preferences)
                XCTAssertEqual(observed.wheels, before.wheels)
                XCTAssertEqual(observed.rules, before.rules)
                XCTAssertEqual(defaults.string(forKey: GuideLaunch.deviceKey), GuideDevice.pad.rawValue)
            }
            let previous = state.config
            state.completeGuide(device: .mouse, profile: .custom)
            XCTAssertEqual(state.selectedSection, .panel)
            XCTAssertEqual(state.config, previous)
        }
    }

    func testPracticeDistinguishesHoldDragDoubleClickWithoutExecutingActions() {
        XCTAssertFalse(GuideLesson.wheel.passes(delta: .zero, armed: false, clicks: 1))
        XCTAssertTrue(GuideLesson.wheel.passes(delta: .zero, armed: true, clicks: 1))
        XCTAssertFalse(GuideLesson.desktop.passes(delta: .init(width: 10, height: 85), armed: false, clicks: 1))
        XCTAssertTrue(GuideLesson.desktop.passes(delta: .init(width: -70, height: 3), armed: false, clicks: 1))
        XCTAssertFalse(GuideLesson.capture.passes(delta: .init(width: 25, height: 24), armed: false, clicks: 1))
        XCTAssertTrue(GuideLesson.capture.passes(delta: .init(width: -25, height: 24), armed: true, clicks: 1))
        XCTAssertFalse(GuideLesson.collect.passes(delta: .zero, armed: false, clicks: 1))
        XCTAssertTrue(GuideLesson.collect.passes(delta: .zero, armed: false, clicks: 2))
        XCTAssertTrue(GuideLesson.allCases.allSatisfy { $0.accepts(button: 0) })
        XCTAssertFalse(GuideLesson.desktop.accepts(button: 1))
    }

    @MainActor
    func testInputSampleIgnoresSyntheticAndTracksHIDNumbersAndWheelTypes() throws {
        let event = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: .otherMouseDown,
                                            mouseCursorPosition: .zero, mouseButton: .center))
        var values = InputSnapshot()
        event.setIntegerValueField(.mouseEventButtonNumber, value: 3)
        values.observe(type: .otherMouseDown, event: event)
        XCTAssertEqual(values.observed, [4])
        XCTAssertEqual(values.lastButton, 4)
        event.setIntegerValueField(.mouseEventButtonNumber, value: 4)
        values.observe(type: .otherMouseDown, event: event)
        XCTAssertEqual(values.observed, [4, 5])
        let wheel = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0))
        wheel.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
        values.observe(type: .scrollWheel, event: wheel)
        XCTAssertEqual(values.continuous, false)
        wheel.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        values.observe(type: .scrollWheel, event: wheel)
        XCTAssertEqual(values.continuous, true)
        values.observe(type: .tapDisabledByTimeout, event: event)
        XCTAssertEqual(values.interruptions, 1)
        let before = values
        values.observe(type: .keyDown, event: event)
        event.setIntegerValueField(.eventSourceUserData, value: SystemActionExecutor.syntheticEventTag)
        values.observe(type: .leftMouseDown, event: event)
        XCTAssertEqual(values, before)
    }

    func testDeviceDetectionAcrossReportedUSBAndBluetoothProfiles() {
        let mousePair = ["DeviceUsagePage": 1, "DeviceUsage": 2]
        let touchPair = ["DeviceUsagePage": 13, "DeviceUsage": 5]
        for name in ["MX Master 3S", "Logitech G502", "Razer DeathAdder", "ROG Harpe Ace", "USB Mouse"] {
            let first = DeviceRegistry.classify(productName: name, vendorID: 1, productID: 2, transportRaw: "USB", locationID: 1)
            let second = DeviceRegistry.classify(productName: name, vendorID: 1, productID: 2, transportRaw: "USB", locationID: 2)
            XCTAssertNotEqual(first.id, second.id)
            XCTAssertTrue(HIDDeviceMonitor.reportsMouse(first, primaryPage: 1, primaryUsage: 2, pairs: []))
        }
        let magic = DeviceRegistry.classify(productName: "Magic Mouse", vendorID: 0x05ac, productID: 1, transportRaw: "Bluetooth")
        XCTAssertTrue(HIDDeviceMonitor.reportsMouse(magic, primaryPage: 1, primaryUsage: 2, pairs: [mousePair, touchPair]))
        XCTAssertFalse(HIDDeviceMonitor.reportsMouse(magic, primaryPage: 13, primaryUsage: 5, pairs: [touchPair]))
        XCTAssertEqual(magic.transport, .bluetooth)
        for name in ["Magic Trackpad", "Apple Internal Keyboard / Trackpad"] {
            let pad = DeviceRegistry.classify(productName: name, vendorID: 0x05ac, productID: 2, transportRaw: "USB")
            XCTAssertFalse(HIDDeviceMonitor.reportsMouse(pad, primaryPage: 1, primaryUsage: 2, pairs: [mousePair]))
        }
    }

    func testNewPagesHaveDiscoverableSearchTerms() {
        XCTAssertEqual(SettingsSection.results(for: "设备诊断").first?.section, .general)
        XCTAssertEqual(SettingsSection.results(for: "使用引导").first?.section, .general)
        XCTAssertEqual(SettingsSection.results(for: "发送前确认").first?.section, .privacy)
    }
}
