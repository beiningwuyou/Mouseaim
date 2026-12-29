import XCTest
@testable import MacMouseCore

final class RuleOverrideTests: XCTestCase {
    private let edge = AppExecutionContext(bundleIdentifier: "com.microsoft.edgemac", appName: "Microsoft Edge")
    private let start = Point2D(x: 85, y: 50)

    func testExactIdentifiersTakePriorityAndNamesNeverUseSubstrings() {
        var config = MacMouseConfiguration.default
        config.rules = [
            .init(id: "name", name: "Code", gestureEnabled: false),
            .init(id: "identified", name: "Code", bundleIdentifier: "example.code"),
            .init(id: "beta", name: "Code Beta", bundleIdentifier: "example.beta")
        ]
        XCTAssertEqual(config.resolveRule(bundleIdentifier: "EXAMPLE.CODE", appName: "Code")?.id, "identified")
        XCTAssertEqual(config.resolveRule(bundleIdentifier: "example.code", appName: "Another language")?.id, "identified")
        XCTAssertEqual(config.resolveRule(bundleIdentifier: nil, appName: "code")?.id, "name")
        XCTAssertNil(config.resolveRule(bundleIdentifier: "example.other", appName: "Code Beta"))
        XCTAssertNil(config.resolveRule(bundleIdentifier: "com.apple.dt.Xcode", appName: "Xcode"))
        XCTAssertNil(config.resolveRule(bundleIdentifier: nil, appName: "Cod"))
    }

    func testAddingOnlyScrollOverrideDoesNotChangePanelOrGestures() {
        var config = MacMouseConfiguration.default
        config.rules.append(.init(name: "Edge", bundleIdentifier: edge.bundleIdentifier, scrollEnabled: false))
        config.usesAppPanels = true
        XCTAssertEqual(config.gestureContext(for: edge), .browser)
        XCTAssertFalse(config.resolvedRule(for: edge).scrollEnabled)
        XCTAssertEqual(SmoothScrollEngine().ingest(.init(deltaY: 1, isContinuous: false), config: config,
                                                  appContext: edge), .passThrough)
        config.preferences.doubleRightClickToCollect = false
        XCTAssertFalse(config.resolvedRule(for: edge).doubleRightClickToCollect)
        config.preferences.rightHoldCaptureEnabled = false
        XCTAssertFalse(config.resolvedRule(for: edge).rightHoldCaptureEnabled)
    }

    func testInheritedValuesRemainReadableByPreviousVersion() throws {
        struct LegacyRule: Decodable {
            let profile: PanelContext
            let gestureEnabled: Bool
            let scrollEnabled: Bool
        }
        let rule = AppRule(name: "Edge", bundleIdentifier: edge.bundleIdentifier, scrollEnabled: false)
        let data = try JSONEncoder().encode(rule)
        let previous = try JSONDecoder().decode(LegacyRule.self, from: data)
        XCTAssertEqual(previous.profile, .browser)
        XCTAssertTrue(previous.gestureEnabled)
        XCTAssertFalse(previous.scrollEnabled)
        XCTAssertEqual(try JSONDecoder().decode(AppRule.self, from: data), rule)
    }

    func testCopyAndClearOverridesPreserveIdentityAndRespectMasterSwitches() throws {
        var config = MacMouseConfiguration.default
        config.usesAppPanels = true
        config.preferences.doubleRightClickToCollect = false
        config.preferences.rightHoldCaptureEnabled = false
        let template = AppRule(name: "template", profile: .finder, scrollEnabled: false,
                               doubleRightClickToCollect: true, rightHoldCaptureEnabled: true)
        let original = AppRule(name: "Edge", bundleIdentifier: edge.bundleIdentifier)
        var draft = original
        draft.copyOverrides(from: template)
        XCTAssertEqual(draft.id, original.id)
        XCTAssertEqual(draft.name, original.name)
        XCTAssertEqual(draft.bundleIdentifier, original.bundleIdentifier)
        config.rules = [draft]
        let effective = config.resolvedRule(for: edge)
        XCTAssertEqual(effective.profile, .finder)
        XCTAssertTrue(effective.doubleRightClickToCollect)
        XCTAssertTrue(effective.rightHoldCaptureEnabled)
        XCTAssertFalse(effective.scrollEnabled)
        XCTAssertTrue(config.monitorsBasketClicks)
        config.preferences.fileBasketEnabled = false
        XCTAssertFalse(config.monitorsBasketClicks)
        XCTAssertFalse(config.resolvedRule(for: edge).doubleRightClickToCollect)
        XCTAssertTrue(config.resolvedRule(for: edge).rightHoldCaptureEnabled)
        config.preferences.fileBasketEnabled = true
        config.rules[0].gestureEnabled = false
        XCTAssertNil(config.gestureContext(for: edge))
        XCTAssertFalse(config.resolvedRule(for: edge).rightHoldCaptureEnabled)
        XCTAssertFalse(config.resolvedRule(for: edge).doubleRightClickToCollect)
        config.rules[0].copyOverrides(from: nil)
        XCTAssertEqual(config.rules[0], original)
        XCTAssertEqual(config.gestureContext(for: edge), .browser)
        XCTAssertFalse(config.monitorsBasketClicks)
    }

    func testRightButtonIndependentCollectionAndHoldWithSeparateDeviceTimes() {
        var config = MacMouseConfiguration.default
        config.preferences.holdDelayMs = 225
        config.preferences.trackpadHoldDelayMs = 625
        for collect in [false, true] {
            config.preferences.doubleRightClickToCollect = collect
            for capture in [false, true] {
                config.preferences.rightHoldCaptureEnabled = capture
                for pad in [false, true] {
                    let engine = MouseGestureEngine()
                    let output = engine.handleMouseDown(button: .right, at: start, nowMs: 0, config: config,
                        appContext: edge, trackNativeClick: collect, trackpadInput: pad)
                    if capture {
                        XCTAssertEqual(output, [.scheduleHoldTimer(token: 1, delayMs: pad ? 625 : 225), .consume])
                    } else {
                        XCTAssertEqual(output, collect ? [.consume] : [.passThrough])
                        XCTAssertEqual(engine.handleHoldTimerFired(token: 1, config: config, trackpadSecondary: pad), [])
                    }
                    XCTAssertEqual(config.monitorsBasketClicks, collect)
                }
            }
        }
        let panel = MouseGestureEngine().handleMouseDown(button: .middle, at: start, nowMs: 0,
            config: config, appContext: edge, trackpadInput: true)
        XCTAssertEqual(panel, [.scheduleHoldTimer(token: 1, delayMs: 625), .consume])
    }

    func testSchemaFourDefaultsAndIndependentSettingsRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(baseDirectory: directory)
        var legacy = MacMouseConfiguration.default
        legacy.schemaVersion = 4
        legacy.preferences = try JSONDecoder().decode(MacMousePreferences.self, from:
            Data(#"{"holdDelayMs":425,"deviceScope":"harpeAceOnly"}"#.utf8))
        legacy.rules = try JSONDecoder().decode([AppRule].self, from:
            Data(#"[{"id":"a","name":"Edge","bundleIdentifier":"com.microsoft.edgemac","profile":"browser","gestureEnabled":true,"scrollEnabled":false}]"#.utf8))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(legacy).write(to: store.configFileURL)
        var value = store.load()
        XCTAssertEqual(value.preferences.deviceScope, .harpeAceOnly)
        XCTAssertEqual(value.preferences.trackpadHoldDelayMs, 425)
        XCTAssertEqual(value.preferences.collectionSources, Set(BasketSource.allCases))
        XCTAssertTrue(value.preferences.doubleRightClickToCollect)
        XCTAssertTrue(value.preferences.rightHoldCaptureEnabled)
        XCTAssertEqual(value.preferences.collectButton, .off)
        XCTAssertFalse(value.resolvedRule(for: edge).scrollEnabled)
        value.preferences.doubleRightClickToCollect = false
        value.preferences.rightHoldCaptureEnabled = false
        value.preferences.trackpadHoldDelayMs = 750
        value.preferences.rightDragThreshold = 8
        value.preferences.collectButton = .front
        value.preferences.collectionSources = [.desktop, .photos]
        value.rules[0].rightHoldCaptureEnabled = true
        XCTAssertEqual(try store.importJSONData(store.exportJSONData(for: value)), value)
        XCTAssertEqual(store.load(), value)
    }

    func testSchemaFiveIgnoresRetiredOptionClickAndDropsItOnExport() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(baseDirectory: directory)
        var expected = MacMouseConfiguration.default
        expected.schemaVersion = 5
        expected.preferences.doubleRightClickToCollect = false
        expected.preferences.collectionSources = [.finder]
        expected.preferences.trackpadHoldDelayMs = 600
        let data = try store.exportJSONData(for: expected)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var preferences = try XCTUnwrap(json["preferences"] as? [String: Any])
        let retiredKey = "optionRightClickToCollect"
        preferences[retiredKey] = true
        json["preferences"] = preferences
        let legacy = try JSONSerialization.data(withJSONObject: json)
        try store.ensureDirectories()
        try legacy.write(to: store.configFileURL)
        let loaded = store.load()
        XCTAssertEqual(loaded, expected)
        XCTAssertFalse(loaded.monitorsBasketClicks)
        XCTAssertEqual(try store.importJSONData(legacy), expected)
        for output in [try store.exportJSONData(for: loaded), try Data(contentsOf: store.configFileURL)] {
            let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: output) as? [String: Any])
            let savedPreferences = try XCTUnwrap(saved["preferences"] as? [String: Any])
            XCTAssertNil(savedPreferences[retiredKey])
        }
    }

    func testIncreasedToleranceRejectsFingerDriftWithoutBreakingNativeDrag() {
        var config = MacMouseConfiguration.default
        config.preferences.rightDragThreshold = 8
        let jitter = Point2D(x: 91, y: 53), drag = Point2D(x: 100, y: 70)
        for pad in [true, false] {
            let engine = MouseGestureEngine()
            _ = engine.handleMouseDown(button: .right, at: start, nowMs: 0, config: config, appContext: edge,
                                       trackpadInput: pad)
            XCTAssertEqual(engine.handleMouseMovedOrDragged(button: .right, at: jitter, config: config), [.consume])
            _ = engine.handleHoldTimerFired(token: 1, config: config, trackpadSecondary: pad)
            let drift = engine.handleMouseMovedOrDragged(button: .right, at: jitter, config: config)
            XCTAssertEqual(drift, pad ? [.updateCapture(start), .consume] : [.consume])
            let released = engine.handleMouseUp(button: .right, at: jitter, config: config)
            XCTAssertEqual(released, pad ? [.continueCaptureWithPrimary, .consume]
                           : [.replayNativeClick(button: .right, location: jitter), .consume])
            _ = engine.handleMouseDown(button: .right, at: start, nowMs: 600, config: config, appContext: edge)
            let moved = engine.handleMouseMovedOrDragged(button: .right, at: drag, config: config)
            XCTAssertTrue(moved.contains(.beginNativeDrag(button: .right, downAt: start)))
            XCTAssertTrue(engine.handleHoldTimerFired(token: 2, config: config).isEmpty)
        }
    }
}
