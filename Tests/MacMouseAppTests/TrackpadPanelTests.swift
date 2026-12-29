import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

final class TrackpadPanelTests: XCTestCase {
    private typealias Finger = TrackpadPanelPress.Finger
    private let origin = CGPoint(x: 500, y: 400)
    private let target = CGPoint(x: 500, y: 274)

    private func finger(_ id: Int, device: Int = 1, offset: CGFloat = 0) -> Finger {
        Finger(id: id, device: device, point: CGPoint(x: CGFloat(id * 40) + offset, y: 100))
    }

    private var trio: [Finger] { [finger(1), finger(2), finger(3)] }

    private func touching() -> TrackpadPanelPress {
        var press = TrackpadPanelPress()
        XCTAssertEqual(press.contacts(trio, cancelled: false, now: 1), .pass)
        XCTAssertFalse(press.open())
        return press
    }

    private func timing() -> TrackpadPanelPress {
        var press = touching()
        XCTAssertEqual(press.down(at: origin, now: 1.02, physicalButton: true), .startHold)
        return press
    }

    func testFirstPressureStageCanPrecedeOrFollowButtonDown() {
        for pressureFirst in [true, false] {
            var press = touching()
            if pressureFirst {
                XCTAssertEqual(press.pressure(stage: 1, now: 1.01), .pass)
                XCTAssertEqual(press.down(at: origin, now: 1.02, physicalButton: false), .startHold)
            } else {
                XCTAssertEqual(press.down(at: origin, now: 1.02, physicalButton: false), .deferDown)
                XCTAssertFalse(press.open())
                XCTAssertEqual(press.pressure(stage: 1, now: 1.03), .startHold)
            }
            XCTAssertEqual(press.pressure(stage: 1, now: 1.04), .pass)
            XCTAssertEqual(press.drag(to: CGPoint(x: 502, y: 402)), .suppress)
            XCTAssertTrue(press.open())
            XCTAssertFalse(press.open())
            XCTAssertEqual(press.up(), .release)
        }
    }

    func testLightTouchAndSystemDragNeverOpenPanel() {
        var press = touching()
        XCTAssertEqual(press.contacts(trio, cancelled: false, now: 2.0), .pass)
        XCTAssertFalse(press.open())
        XCTAssertEqual(press.down(at: origin, now: 2.01, physicalButton: false), .deferDown)
        XCTAssertFalse(press.open())
        XCTAssertEqual(press.drag(to: CGPoint(x: 501, y: 400)), .restoreDown)
        XCTAssertEqual(press.drag(to: target), .pass)
        XCTAssertEqual(press.pressure(stage: 1, now: 2.02), .pass)
        XCTAssertFalse(press.open())
        XCTAssertEqual(press.up(), .pass)
    }

    func testEarlyMovementRestoresOriginalPressOnlyOnce() {
        var press = timing()
        XCTAssertEqual(press.drag(to: target), .restoreDown)
        XCTAssertEqual(press.drag(to: origin), .pass)
        XCTAssertEqual(press.up(), .pass)
        XCTAssertFalse(press.open())
    }

    func testShortClickAndEarlyPressureReleaseStayNative() {
        for physical in [true, false] {
            var press = touching()
            XCTAssertEqual(press.down(at: origin, now: 1.01, physicalButton: physical),
                           physical ? .startHold : .deferDown)
            XCTAssertEqual(press.up(), .restoreDown)
            XCTAssertFalse(press.open())
        }
        var press = timing()
        XCTAssertEqual(press.pressure(stage: 0, now: 1.1), .pass)
        XCTAssertFalse(press.open())
        XCTAssertEqual(press.up(), .restoreDown)
    }

    func testStaleContactsOrPressureCannotQualifyAnotherClick() {
        var press = touching()
        XCTAssertEqual(press.down(at: origin, now: 2, physicalButton: true), .pass)
        XCTAssertEqual(press.up(), .pass)
        XCTAssertEqual(press.pressure(stage: 1, now: 2.01), .pass)
        XCTAssertEqual(press.contacts(trio, cancelled: false, now: 2.5), .pass)
        XCTAssertEqual(press.down(at: origin, now: 2.51, physicalButton: false), .deferDown)
        XCTAssertFalse(press.open())
    }

    func testOrdinaryClicksAndMixedDevicesPassThrough() {
        for fingers in [[], [finger(1)], [finger(1), finger(2)],
                        [finger(1), finger(2), finger(3, device: 2)], trio + [finger(4)]] {
            var press = TrackpadPanelPress()
            XCTAssertEqual(press.contacts(fingers, cancelled: false, now: 1), .pass)
            XCTAssertEqual(press.down(at: origin, now: 1.01, physicalButton: true), .pass)
            XCTAssertFalse(press.open())
            XCTAssertEqual(press.up(), .pass)
        }
    }

    func testContactChangesBlockReentryUntilAllFingersLift() {
        for changed in [[finger(1), finger(2)], trio + [finger(4)],
                        [finger(1), finger(4), finger(3)],
                        [finger(1), finger(2, offset: 12), finger(3)]] {
            var press = timing()
            XCTAssertEqual(press.contacts(changed, cancelled: false, now: 1.10), .pass)
            XCTAssertEqual(press.contacts(trio, cancelled: false, now: 1.15), .pass)
            XCTAssertFalse(press.open())
            XCTAssertEqual(press.up(), .restoreDown)
            XCTAssertEqual(press.down(at: origin, now: 1.16, physicalButton: true), .pass)
            XCTAssertEqual(press.up(), .pass)
            XCTAssertEqual(press.contacts([], cancelled: false, now: 1.20), .pass)
            XCTAssertEqual(press.contacts(trio, cancelled: false, now: 1.30), .pass)
            XCTAssertEqual(press.down(at: origin, now: 1.31, physicalButton: true), .startHold)
        }
    }

    func testCancellationAndFourthFingerDismissWithoutExecuting() {
        for cancelled in [true, false] {
            var press = timing()
            XCTAssertTrue(press.open())
            XCTAssertEqual(press.drag(to: target), .move)
            XCTAssertEqual(press.contacts(cancelled ? [] : trio + [finger(4)], cancelled: cancelled, now: 2), .cancel)
            XCTAssertEqual(press.drag(to: target), .suppress)
            XCTAssertEqual(press.up(), .suppress)
            XCTAssertEqual(press.phase, .idle)
        }
    }

    func testPressureOrFingerLiftBeforeMouseUpReleasesExactlyOnce() {
        for pressureFirst in [true, false] {
            var press = timing()
            XCTAssertTrue(press.open())
            if pressureFirst {
                XCTAssertEqual(press.pressure(stage: 0, now: 2), .release)
                XCTAssertEqual(press.contacts([], cancelled: false, now: 2.01), .pass)
            } else {
                XCTAssertEqual(press.contacts([], cancelled: false, now: 2), .release)
                XCTAssertEqual(press.pressure(stage: 0, now: 2.01), .pass)
            }
            XCTAssertEqual(press.up(), .suppress)
            XCTAssertEqual(press.phase, .idle)
        }
    }

    func testResetPreventsLateTimerAndOrphanRelease() {
        var press = timing()
        press.reset()
        XCTAssertFalse(press.open())
        XCTAssertEqual(press.up(), .suppress)
        XCTAssertEqual(press.down(at: origin, now: 1.08, physicalButton: true), .pass)
        XCTAssertEqual(press.up(), .pass)
    }

    func testTrackpadUsesExistingPanelAndAllowsSingleFingerSteering() {
        var config = MacMouseConfiguration.default
        config.preferences.holdDelayMs = 250
        config.keys[.middle] = KeyBinding(click: "copy", hold: "clipboard", drag: "spaces")
        config.keys[.middle]?.holdUp = "paste"
        config.sharedTools = ["commands", "ai"]
        let panel = config.forTrackpadPanel
        XCTAssertEqual(panel.binding(for: .middle),
                       KeyBinding(click: "none", hold: "panel", drag: "none", left: "none", right: "none"))
        XCTAssertEqual(config.binding(for: .middle).hold, "clipboard")
        XCTAssertEqual(panel.panelLayout(for: .finder), config.panelLayout(for: .finder))

        var press = timing()
        let engine = MouseGestureEngine()
        let app = AppExecutionContext(bundleIdentifier: "com.apple.finder")
        let start = Point2D(x: origin.x, y: origin.y)
        let end = Point2D(x: target.x, y: target.y)
        let down = engine.handleMouseDown(button: .middle, at: start, nowMs: 1020, config: panel, appContext: app)
        guard case .scheduleHoldTimer(let token, 250) = down.first else { return XCTFail("Missing hold timer") }
        XCTAssertEqual(press.contacts([finger(3), finger(2, offset: 2), finger(1)], cancelled: false, now: 1.2), .pass)
        XCTAssertTrue(press.open())
        XCTAssertEqual(engine.handleHoldTimerFired(token: token, config: panel),
                       [.openRadialPanel(center: start, context: .finder)])
        XCTAssertEqual(press.contacts([finger(2)], cancelled: false, now: 1.4), .pass)
        XCTAssertEqual(press.drag(to: target), .move)
        XCTAssertEqual(engine.handleMouseMovedOrDragged(button: .middle, at: end, config: panel, appContext: app),
                       [.updateRadialPanelHighlight(slotIndex: 0), .consume])
        XCTAssertEqual(press.up(), .release)
        XCTAssertEqual(engine.handleMouseUp(button: .middle, at: end, config: panel, appContext: app),
                       [.closeRadialPanel, .executeAction(actionID: "commands", context: .finder), .consume])
        XCTAssertEqual(engine.state, .idle)
    }

    func testHiddenTrackpadPanelLeavesPrimaryPressToTheApp() {
        let finder = AppExecutionContext(bundleIdentifier: "com.apple.finder")
        let mapped = AppExecutionContext(bundleIdentifier: "test.mapped")
        var config = MacMouseConfiguration.default
        config.usesAppPanels = true
        config.rules = [AppRule(name: "Mapped", bundleIdentifier: "test.mapped", profile: .finder)]
        config.editPanel(.finder) {
            $0.showWheel = false
            $0.showTools = false
        }
        XCTAssertFalse(config.canOpenTrackpadPanel(in: finder))
        XCTAssertFalse(config.canOpenTrackpadPanel(in: mapped))
        XCTAssertTrue(config.canOpenTrackpadPanel(in: .init(bundleIdentifier: "test.global")))

        config.editPanel(.finder) { $0.showTools = true }
        XCTAssertTrue(config.canOpenTrackpadPanel(in: mapped))
        config.rules[0].gestureEnabled = false
        XCTAssertFalse(config.canOpenTrackpadPanel(in: mapped))
    }

    func testSharedTrackpadPanelCanShowOnlyAvailableBrowserTools() {
        var config = MacMouseConfiguration.default
        let app = AppExecutionContext(bundleIdentifier: "com.apple.Safari")
        let tool = BrowserTool("Example")
        config.sharedTools = []
        config.browserTools = [tool.id]
        XCTAssertFalse(config.canOpenTrackpadPanel(in: .init(bundleIdentifier: "com.apple.finder")))
        XCTAssertTrue(config.forBrowserWindow([tool]).canOpenTrackpadPanel(in: app))
        XCTAssertFalse(config.forBrowserWindow([]).canOpenTrackpadPanel(in: app))
    }

    func testTrackpadRespectsDisabledAppsAndCancelsAcrossApps() {
        var config = MacMouseConfiguration.default
        config.usesAppPanels = true
        config.rules = [
            AppRule(name: "Disabled", bundleIdentifier: "test.disabled", profile: .global, gestureEnabled: false),
            AppRule(name: "Enabled", bundleIdentifier: "test.enabled", profile: .browser)
        ]
        let panel = config.forTrackpadPanel
        let disabled = AppExecutionContext(bundleIdentifier: "test.disabled")
        let enabled = AppExecutionContext(bundleIdentifier: "test.enabled")
        let engine = MouseGestureEngine()
        let point = Point2D(x: origin.x, y: origin.y)
        XCTAssertEqual(engine.handleMouseDown(button: .middle, at: point, nowMs: 0, config: panel, appContext: disabled),
                       [.passThrough])
        XCTAssertEqual(engine.state, .idle)
        let down = engine.handleMouseDown(button: .middle, at: point, nowMs: 50, config: panel, appContext: enabled)
        guard case .scheduleHoldTimer(let token, _) = down.first else { return XCTFail("Missing hold timer") }
        XCTAssertEqual(engine.handleHoldTimerFired(token: token, config: panel),
                       [.openRadialPanel(center: point, context: .browser)])
        XCTAssertEqual(engine.handleMouseUp(button: .middle, at: .init(x: target.x, y: target.y),
                                            config: panel, appContext: disabled), [.closeRadialPanel, .consume])
    }
}

extension TrackpadPanelTests {
    func testGestureListenerFailureKeepsHealthySessionWithOrWithoutMouse() {
        for mouse in [true, false] {
            let listeners = InputListeners(mouse: mouse, trackpad: true)
            XCTAssertEqual(listeners.recovery(sessionIsLive: true, trackpadIsLive: false), .gesture)
            XCTAssertEqual(listeners.recovery(sessionIsLive: true, trackpadIsLive: true), .none)
            XCTAssertEqual(listeners.recovery(sessionIsLive: false, trackpadIsLive: false), .session)
        }
    }

    func testDisabledListenersDoNotScheduleRecovery() {
        let mouse = InputListeners(mouse: true)
        XCTAssertEqual(mouse.recovery(sessionIsLive: true, trackpadIsLive: false), .none)
        XCTAssertEqual(mouse.recovery(sessionIsLive: false, trackpadIsLive: false), .session)
        XCTAssertEqual(InputListeners().recovery(sessionIsLive: false, trackpadIsLive: false), .none)
    }

    func testListenerSelectionKeepsTrackpadIndependentButRespectsPauseAndPermission() {
        var prefs = MacMousePreferences()
        func plan(_ gate: DeviceTapGateDecision, _ access: MouseAccess = .global,
                  allowTap: Bool = true, hasMouse: Bool = false) -> InputListeners {
            .requested(allowTap: allowTap, access: access, preferences: prefs, devices: gate, hasExternalMouse: hasMouse)
        }
        let disconnected = DeviceRegistry.evaluateTapGate(devices: [], scope: .harpeAceOnly)
        let ambiguous = DeviceTapGateDecision.blockAmbiguousMultipleMice(reason: "test")
        let connected = DeviceTapGateDecision.allow(warning: nil)
        XCTAssertEqual(plan(disconnected), InputListeners(trackpad: true, secondary: .trackpadOnly))
        XCTAssertEqual(plan(disconnected, hasMouse: true), InputListeners(trackpad: true, secondary: .mixed))
        XCTAssertEqual(plan(ambiguous, hasMouse: true), InputListeners(mouse: false, trackpad: true, secondary: .mixed))
        XCTAssertEqual(plan(connected, hasMouse: true), InputListeners(mouse: true, trackpad: true, secondary: .mixed))
        XCTAssertEqual(plan(connected, allowTap: false, hasMouse: true), InputListeners())
        XCTAssertEqual(plan(disconnected, allowTap: false), InputListeners())
        XCTAssertEqual(plan(connected, .limited, hasMouse: true), InputListeners())
        XCTAssertEqual(plan(disconnected, .limited), InputListeners())
        XCTAssertEqual(plan(disconnected, .missing), InputListeners())
        prefs.trackpadPanelEnabled = false
        XCTAssertEqual(plan(disconnected), InputListeners(secondary: .trackpadOnly))
        XCTAssertEqual(plan(connected, hasMouse: true), InputListeners(mouse: true, trackpad: false, secondary: .mixed))
        prefs.trackpadPanelEnabled = true
        prefs.enabled = false
        XCTAssertEqual(plan(connected, hasMouse: true), InputListeners())
    }
}

extension TrackpadPanelTests {
    func testSyntheticDownThenPhysicalDownArmsOnlyOnce() {
        var press = touching()
        XCTAssertEqual(press.down(at: origin, now: 1.02, physicalButton: false), .deferDown)
        XCTAssertEqual(press.down(at: origin, now: 1.07, physicalButton: true), .startHold)
        XCTAssertEqual(press.down(at: origin, now: 1.08, physicalButton: true), .suppress)
        XCTAssertTrue(press.open())
        XCTAssertEqual(press.up(), .release)
    }

    func testFreePointerMotionCancelsHoldAndDoesNotLoseNativeUp() {
        var press = timing()
        press.pointerMoved(to: target)
        XCTAssertFalse(press.open())
        XCTAssertEqual(press.up(), .restoreDown)
        XCTAssertEqual(press.up(), .pass)
    }

    func testNewClickClearsTailWhenPreviousReleaseWasLost() {
        var press = timing()
        XCTAssertTrue(press.open())
        press.reset()
        press.beginPrimarySequence()
        XCTAssertFalse(press.canPress)
        XCTAssertEqual(press.drag(to: target), .pass)
        XCTAssertEqual(press.up(), .pass)
    }
}
