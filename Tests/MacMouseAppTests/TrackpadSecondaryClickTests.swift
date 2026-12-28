import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

/// Exercise the subscription and routing used by the session tap as well as
/// the downstream recognizers. No global events or screen access required.
final class TrackpadSecondaryClickTests: XCTestCase {
    private let finder = AppExecutionContext(bundleIdentifier: "com.apple.finder")
    private let start = Point2D(x: 100, y: 100)
    private let end = Point2D(x: 300, y: 250)

    private func listeners(_ config: MacMouseConfiguration, mice: [DetectedMouseDevice] = []) -> InputListeners {
        let gate = DeviceRegistry.evaluateTapGate(devices: mice, scope: config.preferences.deviceScope)
        return .requested(allowTap: true, access: .global, preferences: config.preferences,
                          devices: gate, hasExternalMouse: !mice.isEmpty)
    }

    func testSecondaryClickHasFullSequenceEvenWhenPanelOrBasketIsOff() {
        for panel in [true, false] {
            for basket in [true, false] {
                var config = MacMouseConfiguration.default
                config.preferences.trackpadPanelEnabled = panel
                config.preferences.fileBasketEnabled = basket
                let plan = listeners(config)
                XCTAssertTrue(plan.needsSession)
                XCTAssertTrue(plan.handlesSecondaryClick)
                XCTAssertEqual(plan.secondary, .trackpadOnly)
                XCTAssertEqual(plan.recovery(sessionIsLive: false, trackpadIsLive: false), .session)
                XCTAssertEqual(plan.recovery(sessionIsLive: true, trackpadIsLive: false), panel ? .gesture : .none)
                let mask = plan.eventMask(for: config)
                for type: CGEventType in [.rightMouseDown, .rightMouseDragged, .mouseMoved, .rightMouseUp] {
                    XCTAssertNotEqual(mask & (1 << type.rawValue), 0)
                    XCTAssertTrue(plan.routesToMouseEngine(type))
                }
                for type: CGEventType in [.leftMouseDown, .leftMouseDragged, .leftMouseUp,
                                          .otherMouseDown, .otherMouseDragged, .otherMouseUp, .scrollWheel] {
                    XCTAssertFalse(plan.routesToMouseEngine(type))
                }
                if basket {
                    for type: CGEventType in [.leftMouseDown, .otherMouseDown, .scrollWheel] {
                        XCTAssertNotEqual(mask & (1 << type.rawValue), 0)
                    }
                }
            }
        }
    }

    func testMouseScopeDoesNotTreatAnExcludedMouseAsATrackpad() {
        let other = DeviceRegistry.classify(productName: "USB Mouse", vendorID: 42, productID: 5, transportRaw: "USB")
        var config = MacMouseConfiguration.default
        config.preferences.deviceScope = .harpeAceOnly
        let excluded = listeners(config, mice: [other])
        XCTAssertTrue(excluded.trackpad)
        XCTAssertTrue(excluded.handlesSecondaryClick)
        XCTAssertFalse(excluded.mouse)
        XCTAssertFalse(excluded.routesToMouseEngine(.otherMouseDown))
        XCTAssertEqual(excluded.secondarySource(touch: false, supportsPressure: false, recentPair: true), .native)
        XCTAssertEqual(excluded.secondarySource(touch: true, supportsPressure: false, recentPair: false), .trackpad)
        XCTAssertEqual(excluded.secondarySource(touch: false, supportsPressure: true, recentPair: false), .trackpad)
        config.preferences.deviceScope = .allExternalMice
        let included = listeners(config, mice: [other])
        XCTAssertTrue(included.mouse)
        XCTAssertEqual(included.secondary, .mixed)
        XCTAssertTrue(included.routesToMouseEngine(.rightMouseDown))
        XCTAssertTrue(included.routesToMouseEngine(.otherMouseDown))
        XCTAssertEqual(listeners(config).secondary, .trackpadOnly)
        config.preferences.enabled = false
        XCTAssertEqual(listeners(config).eventMask(for: config), 0)
    }

    func testSharedMappingsKeepMouseAndTrackpadHoldsSeparateAcrossHotPlug() throws {
        let rog = DeviceRegistry.classify(productName: DeviceRegistry.hardwareModel, vendorID: DeviceRegistry.asusVendorID,
                                          productID: DeviceRegistry.harpeAceBluetoothPID, transportRaw: "Bluetooth")
        let other = DeviceRegistry.classify(productName: "USB Mouse", vendorID: 42, productID: 5, transportRaw: "USB")
        var config = MacMouseConfiguration.default
        config.preferences.trackpadPanelEnabled = false
        for mice in [[rog], [rog, other], [other]] {
            let plan = listeners(config, mice: mice)
            XCTAssertTrue(plan.mouse)
            XCTAssertTrue(plan.needsGestureTap)
            XCTAssertFalse(plan.trackpad)
            XCTAssertEqual(plan.recovery(sessionIsLive: true, trackpadIsLive: false), .gesture)
            XCTAssertEqual(plan.secondarySource(touch: false, supportsPressure: true, recentPair: false), .trackpad)
            XCTAssertEqual(plan.secondarySource(touch: false, supportsPressure: false, recentPair: true), .trackpad)
            for pad in [false, true] {
                let down = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: .rightMouseDown,
                                                mouseCursorPosition: .zero, mouseButton: .right))
                down.setIntegerValueField(.mouseEventSubtype, value: pad ? Int64(NSEvent.EventSubtype.touch.rawValue) : 0)
                let input = plan.secondarySource(for: down, recentPair: false)
                XCTAssertEqual(input, pad ? .trackpad : .mouse)
                let engine = MouseGestureEngine()
                let outputs = engine.handleMouseDown(button: .right, at: start, nowMs: 0, config: config, appContext: finder)
                guard case .scheduleHoldTimer(let token, 350) = outputs.first else { return XCTFail("Missing hold timer") }
                XCTAssertEqual(engine.handleHoldTimerFired(token: token, config: config, trackpadSecondary: input == .trackpad),
                               pad ? [.beginCapture(start)] : [])
                XCTAssertEqual(engine.handleMouseUp(button: .right, at: start, config: config, appContext: finder),
                               pad ? [.continueCaptureWithPrimary, .consume] : [.replayNativeClick(button: .right, location: start), .consume])
            }
        }
        XCTAssertFalse(listeners(config).needsGestureTap)
        XCTAssertEqual(listeners(config).secondary, .trackpadOnly)
        config.preferences.enabled = false
        XCTAssertEqual(listeners(config, mice: [other]).secondarySource(touch: true, supportsPressure: true, recentPair: true), .native)
    }

    func testTwoFingerScrollAndStalePressureCannotTurnAMousePressIntoATrackpadPress() {
        var contact = TwoFingerContact()
        contact.pressure(stage: 1, now: 0)
        contact.update(isPair: true)
        XCTAssertFalse(contact.recentlyPressed(at: 0.01))
        contact.pressure(stage: 1, now: 1)
        XCTAssertTrue(contact.recentlyPressed(at: 1.03))
        contact.pressure(stage: 1, now: 1.5)
        XCTAssertFalse(contact.recentlyPressed(at: 1.51))
        contact.pressure(stage: 0, now: 2)
        contact.pressure(stage: 1, now: 2.01)
        XCTAssertTrue(contact.recentlyPressed(at: 2.02))
        contact.update(isPair: false)
        XCTAssertFalse(contact.recentlyPressed(at: 2.03))
    }

    func testTrackpadSelectionIgnoresMouseRecordingChordAndNewDownClearsLostRelease() throws {
        let engine = MouseGestureEngine()
        try arm(engine)
        XCTAssertEqual(engine.handleMouseDown(button: .middle, at: start, nowMs: 410, config: .default, appContext: finder), [.consume])
        XCTAssertEqual(engine.handleMouseUp(button: .middle, at: start, config: .default), [.consume])
        XCTAssertEqual(engine.handleMouseUp(button: .right, at: start, config: .default), [.continueCaptureWithPrimary, .consume])
        try arm(engine)
        XCTAssertEqual(engine.reset(), [.cancelCapture])
        XCTAssertTrue(engine.pendingCaptureReleases.contains(.right))
        engine.beginSecondarySequence()
        XCTAssertEqual(engine.handleMouseUp(button: .right, at: start, config: .default), [.passThrough])
    }

    private func arm(_ engine: MouseGestureEngine) throws {
        let config = MacMouseConfiguration.default
        let plan = listeners(config)
        let outputs = engine.handleMouseDown(button: .right, at: start, nowMs: 0, config: config, appContext: finder)
        guard case .scheduleHoldTimer(let token, 350) = outputs.first else { return XCTFail("Missing hold timer") }
        XCTAssertEqual(engine.handleHoldTimerFired(token: token, config: config, trackpadSecondary: plan.secondary == .trackpadOnly),
                       [.beginCapture(start)])
        XCTAssertEqual(engine.handleHoldTimerFired(token: token, config: config, trackpadSecondary: true), [])
    }

    func testLongPressCanContinueWithOneFingerOrDragDirectlyWithoutOpeningTwice() throws {
        let engine = MouseGestureEngine()
        try arm(engine)
        XCTAssertEqual(engine.handleMouseMovedOrDragged(button: .right, at: .init(x: 102, y: 101), config: .default), [.updateCapture(start), .consume])
        XCTAssertEqual(engine.handleMouseUp(button: .right, at: start, config: .default, appContext: finder),
                       [.continueCaptureWithPrimary, .consume])
        XCTAssertEqual(engine.state, .idle)
        for point in [Point2D(x: 108, y: 100), Point2D(x: 103, y: 103)] {
            try arm(engine)
            _ = engine.handleMouseMovedOrDragged(button: .right, at: point, config: .default)
            XCTAssertEqual(engine.handleMouseUp(button: .right, at: point, config: .default, appContext: finder),
                           [.continueCaptureWithPrimary, .consume])
        }
        for button: MouseButtonID? in [.right, nil] {
            try arm(engine)
            XCTAssertEqual(engine.handleMouseMovedOrDragged(button: button, at: end, config: .default),
                           [.updateCapture(end), .consume])
            XCTAssertEqual(engine.handleMouseUp(button: .right, at: end, config: .default, appContext: finder),
                           [.finishCapture(end), .consume])
            XCTAssertEqual(engine.state, .idle)
        }
    }

    func testEscapeAppSwitchAndResetDismissArmedOverlayWithoutOpeningMenu() throws {
        let engine = MouseGestureEngine()
        try arm(engine)
        XCTAssertEqual(engine.cancelCapture(), [.cancelCapture])
        XCTAssertEqual(engine.handleMouseUp(button: .right, at: start, config: .default), [.consume])
        try arm(engine)
        XCTAssertEqual(engine.handleMouseUp(button: .right, at: start, config: .default,
                                             appContext: .init(bundleIdentifier: "com.apple.Safari")),
                       [.cancelCapture, .consume])
        try arm(engine)
        XCTAssertEqual(engine.reset(), [.cancelCapture])
        XCTAssertEqual(engine.handleMouseUp(button: .right, at: end, config: .default), [.consume])
    }
}
