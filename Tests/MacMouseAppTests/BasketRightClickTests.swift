import AppKit
import XCTest
import MacMouseCore
@testable import MacMouseApp

/// Drive the real gesture engine and the deferred menu together, without
/// installing a tap or posting any mouse/keyboard events to the user's desktop.
@MainActor
private final class BasketGestureFixture {
    let click = BasketRightClick()
    let engine = MouseGestureEngine()
    var config = MacMouseConfiguration.default
    let context = AppExecutionContext(bundleIdentifier: "com.apple.finder")
    var target = BasketRightClick.Target(source: .finder, pid: 12, window: 32)
    var point = Point2D(x: 50, y: 60)
    var interval = 0.4
    var keys: UInt32 = 0
    var collected = [BasketRightClick.Target]()
    var replayed = [Point2D]()

    init() {
        click.onCollect = { [weak self] in self?.collected.append($0) }
        click.onSingle = { [weak self] _, point in self?.replayed.append(point) }
    }

    @discardableResult
    func down(_ time: Double, screen: Bool = true, input: SecondaryClickSource = .mouse) -> [GestureEngineOutput] {
        click.start(target, at: point, time: time, interval: interval, keyCount: keys, input: input,
                    tolerance: Double(config.preferences.rightDragThreshold))
        return engine.handleMouseDown(button: .right, at: point, nowMs: time * 1000, config: config,
                                      appContext: context, trackNativeClick: true, allowRegion: screen)
    }

    @discardableResult
    func up(_ time: Double) -> [GestureEngineOutput] {
        let state = engine.state
        var outputs = engine.handleMouseUp(button: .right, at: point, config: config, appContext: context)
        click.resolve(&outputs, before: state, at: point, time: time, pid: target.pid, keyCount: keys)
        return outputs
    }
}

final class BasketRightClickTests: XCTestCase {
    @MainActor
    func testMixedClicksOnlyCollectOnTwoConsecutiveReleasesFromTheSameInput() {
        for screen in [false, true] {
            for input in [SecondaryClickSource.mouse, .trackpad] {
                let f = BasketGestureFixture()
                f.down(0, screen: screen, input: input == .mouse ? .trackpad : .mouse)
                f.up(0.04)
                f.down(0.12, screen: screen, input: input)
                f.up(0.16)
                XCTAssertTrue(f.collected.isEmpty)
                f.down(0.24, screen: screen, input: input)
                f.up(0.28)
                XCTAssertEqual(f.collected, [f.target])
            }
        }
    }

    @MainActor
    func testOnlySecondShortReleaseCollectsOnceWithoutOpeningAMenu() async throws {
        let f = BasketGestureFixture()
        XCTAssertEqual(f.down(0), [.scheduleHoldTimer(token: 1, delayMs: 350), .consume])
        XCTAssertEqual(f.up(0.04), [.cancelHoldTimer(token: 1), .consume])
        XCTAssertTrue(f.collected.isEmpty)
        f.point.x += 2
        f.down(0.31)
        XCTAssertTrue(f.collected.isEmpty)
        XCTAssertEqual(f.up(0.46), [.cancelHoldTimer(token: 2), .consume])
        XCTAssertEqual(f.collected, [f.target])
        f.click.moved(to: .zero)
        XCTAssertTrue(f.replayed.isEmpty)
    }

    @MainActor
    func testTrackpadOnlyClickAndDoubleClickDoNotDependOnPanelOrScreenAccess() {
        for screen in [true, false] {
            let f = BasketGestureFixture()
            f.config.preferences.trackpadPanelEnabled = false
            let gate = DeviceRegistry.evaluateTapGate(devices: [], scope: f.config.preferences.deviceScope)
            let plan = InputListeners.requested(allowTap: true, access: .global, preferences: f.config.preferences,
                                                devices: gate, hasExternalMouse: false)
            XCTAssertFalse(plan.mouse)
            XCTAssertFalse(plan.trackpad)
            XCTAssertTrue(plan.handlesSecondaryClick)
            XCTAssertTrue(plan.routesToMouseEngine(.rightMouseDown))
            XCTAssertTrue(plan.routesToMouseEngine(.rightMouseUp))
            XCTAssertTrue(plan.routesToMouseEngine(.mouseMoved))
            f.down(0, screen: screen)
            f.up(0.05)
            f.click.moved(to: CGPoint(x: 60, y: 80))
            XCTAssertEqual(f.replayed, [f.point])
            f.down(1, screen: screen)
            f.up(1.05)
            f.down(1.2, screen: screen)
            f.up(1.25)
            XCTAssertEqual(f.collected, [f.target])
            XCTAssertEqual(f.replayed, [f.point])
        }
    }

    @MainActor
    func testNativeRightAndNoScreenPermissionStillCollect() async throws {
        for hold in ["region", "none"] {
            let f = BasketGestureFixture()
            f.config.keys[.right] = KeyBinding(click: "native", hold: hold)
            XCTAssertEqual(f.down(0, screen: false), [.consume])
            XCTAssertEqual(f.up(0.03), [.consume])
            XCTAssertEqual(f.down(0.14, screen: false), [.consume])
            XCTAssertEqual(f.up(0.16), [.consume])
            XCTAssertEqual(f.collected, [f.target])
        }
    }

    @MainActor
    func testSingleClickTimeoutMovementAndCancellation() async throws {
        let f = BasketGestureFixture()
        f.interval = 0.035
        f.down(0)
        f.up(0.01)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(f.replayed, [f.point])
        f.down(1)
        f.up(1.01)
        f.click.moved(to: CGPoint(x: 100, y: 80))
        f.down(2)
        f.up(2.01)
        f.click.cancel()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(f.replayed, [f.point, f.point])
        XCTAssertTrue(f.collected.isEmpty)
    }

    @MainActor
    func testDifferentTargetKeyNavigationOrMovementCannotFormADoubleClick() async throws {
        for change in 0..<6 {
            let f = BasketGestureFixture()
            f.down(0)
            f.up(0.04)
            switch change {
            case 0: f.point.x += 7
            case 1: f.target = .init(source: .finder, pid: 12, window: 24)
            case 2: f.target = .init(source: .photos, pid: 16, window: 32)
            case 3: f.target = .init(source: .pins([UUID()]), pid: 12, window: 32)
            case 4: f.keys += 1
            default: f.click.cancel()
            }
            f.down(0.2)
            f.up(0.25)
            XCTAssertTrue(f.collected.isEmpty)
            f.click.cancel()
        }
    }

    @MainActor
    func testHoldCaptureOrNativeDragOnSecondPressNeverCollect() async throws {
        let f = BasketGestureFixture()
        f.down(0)
        f.up(0.06)
        f.down(0.15)
        XCTAssertEqual(f.engine.handleHoldTimerFired(token: 2, config: f.config), [])
        let start = f.point
        f.point = Point2D(x: 252, y: 175)
        XCTAssertEqual(f.engine.handleMouseMovedOrDragged(button: .right, at: f.point, config: f.config),
                       [.beginCapture(start), .updateCapture(f.point), .consume])
        XCTAssertEqual(f.up(0.6), [.finishCapture(f.point), .consume])
        f.down(1)
        f.up(1.02)
        f.down(1.1)
        let drag = f.engine.handleMouseMovedOrDragged(button: .right, at: start, config: f.config)
        XCTAssertTrue(drag.contains(.beginNativeDrag(button: .right, downAt: f.point)))
        XCTAssertEqual(f.up(1.2), [.passThrough])
        XCTAssertTrue(f.collected.isEmpty)
        XCTAssertTrue(f.replayed.isEmpty)
    }

    @MainActor
    func testScopeRespectsBasketAndCollectionSwitchesEvenWithLegacyBindings() async throws {
        var c = MacMouseConfiguration.default
        c.preferences = try JSONDecoder().decode(MacMousePreferences.self, from: Data("{}".utf8))
        XCTAssertTrue(c.monitorsBasketClicks)
        c.preferences.doubleRightClickToCollect = false
        XCTAssertFalse(try JSONDecoder().decode(MacMouseConfiguration.self, from: JSONEncoder().encode(c)).monitorsBasketClicks)
        c.preferences.doubleRightClickToCollect = true
        c.preferences.fileBasketEnabled = false
        XCTAssertFalse(c.monitorsBasketClicks)
        c.preferences.fileBasketEnabled = true
        c.keys[.right] = .init(click: "copy")
        XCTAssertTrue(c.monitorsBasketClicks)
        c.preferences.enabled = false
        XCTAssertFalse(c.monitorsBasketClicks)
        XCTAssertNil(BasketRightClick.Source(app: "com.apple.TextEdit"))
        XCTAssertEqual(BasketRightClick.Source(app: "com.apple.Safari"), .browser)
        XCTAssertEqual(BasketRightClick.Source(app: "com.google.Chrome"), .browser)
        XCTAssertEqual(BasketRightClick.Source(app: "com.apple.finder"), .finder)
        XCTAssertEqual(BasketRightClick.Source(app: "com.apple.Photos"), .photos)
    }

    @MainActor
    func testClearingDisablingAndQuittingReleasePendingCollections() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(configStore: ConfigStore(baseDirectory: root), allowEventTap: false, startMonitors: false)
        let collect = try XCTUnwrap(state.eventTapController.onBasketCollect)
        let photo = BasketRightClick.Target(source: .photos, pid: -1, window: 0)
        collect(photo)
        XCTAssertTrue(state.fileBasket.collecting)
        state.fileBasket.clear()
        XCTAssertFalse(state.fileBasket.collecting)

        collect(photo)
        XCTAssertTrue(state.fileBasket.collecting)
        state.config.preferences.fileBasketEnabled = false
        state.persistConfig()
        XCTAssertFalse(state.fileBasket.collecting)
        collect(photo)
        XCTAssertFalse(state.fileBasket.collecting)

        state.config.preferences.fileBasketEnabled = true
        state.persistConfig()
        collect(photo)
        XCTAssertTrue(state.fileBasket.collecting)
        state.shutdown()
        XCTAssertFalse(state.fileBasket.collecting)
        await Task.yield()
        XCTAssertTrue(state.fileBasket.contents.items.isEmpty)
    }

    @MainActor
    func testBrowserDoublePressUsesSecondDownLocationEvenIfPointerMovesBeforeUp() {
        let f = BasketGestureFixture()
        f.target = .init(source: .browser, pid: 77, window: 92)
        f.down(0)
        f.up(0.03)
        f.point.x += 3
        f.down(0.12)
        f.point.x += 2
        f.up(0.15)
        XCTAssertEqual(f.collected, [.init(source: .browser, pid: 77, window: 92,
                                           browserPoint: CGPoint(x: 53, y: 60))])
        XCTAssertTrue(f.replayed.isEmpty)
    }

    @MainActor
    func testPasteRejectsSelfAndAttachmentTargetsThatCouldImportFiles() {
        XCTAssertFalse(BasketPaste.acceptsTarget(pid: 1, bundle: "com.apple.finder"))
        XCTAssertFalse(BasketPaste.acceptsTarget(pid: 1, bundle: "com.apple.Photos"))
        XCTAssertFalse(BasketPaste.acceptsTarget(pid: getpid(), bundle: "example.chat"))
        XCTAssertTrue(BasketPaste.acceptsTarget(pid: 1, bundle: "example.chat"))
        for browser in ["com.apple.Safari", "com.google.Chrome"] {
            XCTAssertFalse(BasketPaste.acceptsTarget(pid: 1, bundle: browser))
            XCTAssertTrue(BasketPaste.acceptsTarget(pid: 1, bundle: browser, plainText: true))
        }
        for bundle in ["com.apple.finder", "com.apple.Photos", "local.macmouse.app"] {
            XCTAssertFalse(BasketPaste.acceptsTarget(pid: 1, bundle: bundle, plainText: true))
        }
    }
}

extension BasketRightClickTests {
    @MainActor
    func testHigherToleranceOnlyAcceptsNearbySecondClick() {
        let f = BasketGestureFixture()
        f.config.preferences.rightDragThreshold = 8
        f.down(0)
        f.up(0.03)
        f.point.x += 7
        f.click.moved(to: CGPoint(x: f.point.x, y: f.point.y))
        f.down(0.16)
        f.up(0.19)
        XCTAssertEqual(f.collected, [f.target])
        XCTAssertTrue(f.replayed.isEmpty)
        f.down(1)
        f.up(1.03)
        f.click.moved(to: CGPoint(x: f.point.x + 9, y: f.point.y))
        XCTAssertEqual(f.replayed, [f.point])
    }

    func testFinderDesktopFilterAvoidsWindowReadWhenScopesMatch() {
        let finder = BasketRightClick.Source.finder
        XCTAssertTrue(finder.allowed(in: [.finder, .desktop]) { XCTFail("unnecessary lookup"); return nil })
        XCTAssertFalse(finder.allowed(in: [.browser]) { XCTFail("unnecessary lookup"); return nil })
        let iconLayer = Int(CGWindowLevelForKey(.desktopIconWindow))
        let normal = NSWindow.Level.normal.rawValue
        XCTAssertTrue(finder.allowed(in: [.desktop]) { iconLayer })
        XCTAssertFalse(finder.allowed(in: [.finder]) { iconLayer })
        XCTAssertTrue(finder.allowed(in: [.finder]) { normal })
        XCTAssertFalse(finder.allowed(in: [.desktop]) { normal })
        XCTAssertFalse(finder.allowed(in: [.desktop]) { nil })
        XCTAssertFalse(finder.allowed(in: [.finder]) { -1 })
        XCTAssertFalse(BasketRightClick.Source.photos.allowed(in: [.browser]) { nil })
        XCTAssertTrue(BasketRightClick.Source.pins([UUID()]).allowed(in: [.pins]) { nil })
    }

    func testOptionRightClickNeverMatchesCollectionAndKeepsNativeModifier() {
        typealias Shortcut = BasketRightClick.ShortcutPress
        XCTAssertTrue(Shortcut.modifiers.contains(.maskAlternate))
        var preferences = MacMousePreferences()
        for side in [BasketDragButton.off, .back, .front] {
            preferences.collectButton = side
            for doubleClick in [false, true] {
                preferences.doubleRightClickToCollect = doubleClick
                XCTAssertFalse(Shortcut.matches(.right, flags: .maskAlternate, preferences: preferences))
                XCTAssertFalse(Shortcut.matches(.right, flags: [.maskAlternate, .maskShift], preferences: preferences))
                XCTAssertFalse(Shortcut.matches(.right, flags: .maskCommand, preferences: preferences))
            }
        }
    }

    func testSideButtonCollectionRequiresShortStationaryPressWithoutModifiers() {
        typealias Shortcut = BasketRightClick.ShortcutPress
        var preferences = MacMousePreferences()
        XCTAssertFalse(Shortcut.matches(.back, flags: [], preferences: preferences))
        preferences.doubleRightClickToCollect = false
        preferences.collectButton = .front
        XCTAssertTrue(Shortcut.matches(.front, flags: [], preferences: preferences))
        preferences.collectButton = .back
        XCTAssertTrue(Shortcut.matches(.back, flags: [], preferences: preferences))
        XCTAssertFalse(Shortcut.matches(.front, flags: [], preferences: preferences))
        XCTAssertFalse(Shortcut.matches(.back, flags: [.maskShift], preferences: preferences))
        XCTAssertFalse(Shortcut.matches(.back, flags: .maskAlternate, preferences: preferences))
        let target = BasketRightClick.Target(source: .browser, pid: 200, window: 23)
        let point = CGPoint(x: 43, y: 49)
        var press = Shortcut(button: .back, target: target, point: point, time: 20, keyCount: 10)
        func release(_ time: Double = 20.10, flags: CGEventFlags = [],
                     key: UInt32 = 10, pid: pid_t = 200) -> BasketRightClick.Target? {
            press.finish(at: point, time: time, keyCount: key, pid: pid, flags: flags, preferences: preferences)
        }
        XCTAssertEqual(release()?.browserPoint, point)
        XCTAssertNil(release(20.75))
        XCTAssertNil(release(flags: .maskAlternate))
        XCTAssertNil(release(key: 11))
        XCTAssertNil(release(pid: 201))
        press.moved(to: CGPoint(x: 50, y: 49))
        XCTAssertNil(release())
    }

    @MainActor
    func testBasketAndDragRemainAvailableWithClickTriggersOff() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let state = AppState(configStore: ConfigStore(baseDirectory: root), allowEventTap: false, startMonitors: false)
        defer { state.shutdown() }
        state.config.preferences.doubleRightClickToCollect = false
        state.persistConfig()
        XCTAssertTrue(state.basketAvailable)
        XCTAssertFalse(state.config.monitorsBasketClicks)
        XCTAssertTrue(state.config.monitorsBasketDrags)
        state.config.preferences.collectButton = .back
        XCTAssertTrue(state.config.monitorsBasketClicks)
        state.config.preferences.collectionSources = []
        XCTAssertFalse(state.config.monitorsBasketClicks)
        XCTAssertTrue(state.basketAvailable)
    }
}
