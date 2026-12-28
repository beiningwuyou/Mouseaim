import XCTest
@testable import MacMouseCore

final class PanelGestureTests: XCTestCase {
    func testEditorTargetsOnlyActualDirectionButtons() {
        let centers: [(Double, Double)] = [(180,62),(263,97),(298,180),(263,263),
                                           (180,298),(97,263),(62,180),(97,97)]
        for (index, xy) in centers.enumerated() {
            XCTAssertEqual(RadialWheelMath.editorSlot(at: .init(x: xy.0, y: xy.1)), index)
            XCTAssertEqual(RadialWheelMath.editorSlot(at: .init(x: xy.0 - 16, y: xy.1 + 20)), index)
        }
        for (x,y) in [(180.0,180.0),(180,392),(221,79),(-10,180),(180,101),(340,179)] {
            XCTAssertNil(RadialWheelMath.editorSlot(at: .init(x: x, y: y)))
        }
    }

    private let finder = AppExecutionContext(bundleIdentifier: "com.apple.finder")
    private let origin = Point2D(x: 500, y: 400)
    private let tools = ["ai", "path", "snip", "clipboard", "copy"]
    private var config: MacMouseConfiguration {
        var value = MacMouseConfiguration.default
        value.usesAppPanels = true
        value.keys[.middle] = KeyBinding(click: "native", hold: "panel", drag: "native")
        return value
    }

    private func open(_ config: MacMouseConfiguration, at press: Point2D? = nil,
                      bounds: Rect2D? = nil, center: Point2D? = nil) -> MouseGestureEngine {
        let engine = MouseGestureEngine()
        let down = engine.handleMouseDown(button: .middle, at: press ?? origin, nowMs: 0,
                                          config: config, appContext: finder)
        guard case .scheduleHoldTimer(let token, _) = down.first else {
            XCTFail("Missing hold timer")
            return engine
        }
        let opened = engine.handleHoldTimerFired(token: token, config: config, visibleBounds: bounds)
        if config.panelLayout(for: .finder).isEmpty {
            XCTAssertTrue(opened.isEmpty)
        } else {
            XCTAssertEqual(opened, [.openRadialPanel(center: center ?? press ?? origin, context: .finder)])
        }
        return engine
    }

    func testDefaultMiddleHoldTargetsAllDailyToolsInEveryApp() {
        let value = MacMouseConfiguration.default
        XCTAssertEqual(value.binding(for: .middle).drag, "spaces")
        let apps: [(AppExecutionContext, PanelContext)] = [
            (finder, .finder),
            (AppExecutionContext(bundleIdentifier: "com.apple.Safari"), .browser),
            (AppExecutionContext(bundleIdentifier: "com.apple.Notes"), .global)
        ]
        for (app, context) in apps {
            for (index, id) in ActionCatalog.dailyToolIDs.enumerated() {
                let engine = MouseGestureEngine()
                let down = engine.handleMouseDown(button: .middle, at: origin, nowMs: 0, config: value, appContext: app)
                guard case .scheduleHoldTimer(let token, let delay) = down.first else {
                    return XCTFail("Missing middle-button hold timer")
                }
                XCTAssertEqual(delay, 350)
                XCTAssertEqual(engine.handleHoldTimerFired(token: token, config: value),
                               [.openRadialPanel(center: origin, context: context)])
                let angle = Double(index) * .pi / 5
                let point = Point2D(x: origin.x + 126 * sin(angle), y: origin.y - 126 * cos(angle))
                let move = engine.handleMouseMovedOrDragged(button: .middle, at: point, config: value, appContext: app)
                XCTAssertEqual(move, [.updateRadialPanelHighlight(slotIndex: index), .consume])
                XCTAssertEqual(engine.handleMouseUp(button: .middle, at: point, config: value, appContext: app),
                               [.closeRadialPanel, .executeAction(actionID: id, context: context), .consume])
                XCTAssertEqual(engine.state, .idle)
            }
        }
    }

    func testSharedWheelCancelsAtOriginOrOutside() {
        let value = MacMouseConfiguration.default
        let tool = Point2D(x: origin.x, y: origin.y - 126)
        for point in [origin, Point2D(x: origin.x - 40, y: origin.y - 40), Point2D(x: origin.x, y: origin.y + 216)] {
            let engine = open(value)
            XCTAssertEqual(engine.handleMouseMovedOrDragged(button: .middle, at: tool, config: value),
                           [.updateRadialPanelHighlight(slotIndex: 0), .consume])
            XCTAssertEqual(engine.handleMouseUp(button: .middle, at: point, config: value), [.closeRadialPanel, .consume])
        }
    }

    func testSharedWheelBottomRightCornerAndBrowserStrip() {
        let value = MacMouseConfiguration.default
        let bounds = Rect2D(x: 1106, y: 1440, width: 1800, height: 1169)
        let press = Point2D(x: 2900, y: 2600)
        let center = Point2D(x: 2718, y: 2421)
        let engine = open(value, at: press, bounds: bounds, center: center)
        XCTAssertEqual(engine.handleMouseUp(button: .middle, at: .init(x: center.x, y: center.y - 126), config: value),
                       [.closeRadialPanel, .executeAction(actionID: "organize", context: .finder), .consume])
        let browser = value.panelLayout(for: .browser)
        let actual = RadialWheelMath.clampedPanelCenter(origin: press, visibleBounds: bounds, layout: browser)
        XCTAssertEqual(actual.y, 2353)
        for i in browser.tools.indices {
            let point = Point2D(x: actual.x + Double(i - 1) * 68, y: actual.y + 216)
            XCTAssertEqual(RadialWheelMath.actionIndex(from: actual, to: point, layout: browser), 10 + i)
        }
    }

    func testDailyShortcutAndReconfigurationAtBottomEdgeOfSecondaryDisplay() {
        var value = MacMouseConfiguration.default
        let shortcut = CustomAction(id: "user-test", name: "示例", type: .appleShortcut, target: "示例")
        value.customActions[shortcut.id] = shortcut
        value.sharedTools = ["clipboard", shortcut.id]
        let bounds = Rect2D(x: -1440, y: -200, width: 1440, height: 900)
        let press = Point2D(x: -1438, y: 696)
        let center = Point2D(x: -1252, y: 512)
        let target = Point2D(x: -1178, y: 410)
        let engine = open(value, at: press, bounds: bounds, center: center)
        XCTAssertEqual(engine.handleMouseUp(button: .middle, at: target, config: value),
                       [.closeRadialPanel, .executeAction(actionID: shortcut.id, context: .finder), .consume])

        let stale = open(value, at: press, bounds: bounds, center: center)
        value.sharedTools = ["ai", "fullRecord"]
        XCTAssertEqual(stale.handleMouseUp(button: .middle, at: target, config: value), [.closeRadialPanel, .consume])
        value.sharedTools = []
        XCTAssertTrue(value.panelLayout(for: .finder).isEmpty)
        XCTAssertEqual(open(value).handleMouseUp(button: .middle, at: origin, config: value), [.consume])
    }

    func testCenteredToolHitBoxesForEveryCountWithAndWithoutWheel() {
        for wheel in [false, true] {
            let choices = wheel ? tools : Array(ActionCatalog.dailyToolIDs.prefix(PanelLayout.maxTools))
            for count in 0...choices.count {
                let layout = PanelLayout(slots: wheel ? Array(repeating: "copy", count: 8) : [],
                                         tools: Array(choices.prefix(count)))
                let top = wheel ? 184.0 : 18.0
                let half = Double(count) * 34
                func index(_ x: Double, _ y: Double) -> Int? {
                    RadialWheelMath.actionIndex(from: origin, to: Point2D(x: origin.x + x, y: origin.y + y),
                                                layout: layout)
                }
                for i in 0..<count {
                    let left = Double(i) * 68 - half
                    XCTAssertEqual(index(left, top), i + 8)
                    XCTAssertEqual(index(left + 67.9, top + 63.9), i + 8)
                }
                if !wheel || count < PanelLayout.maxWheelTools {
                    XCTAssertNil(index(-half - 1, top + 32))
                    XCTAssertNil(index(half, top + 32))
                }
                XCTAssertNil(index(0, top + 64))
                XCTAssertNil(index(-135, top + 100))
                XCTAssertEqual(index(0, top - 1), wheel ? 4 : nil)
                XCTAssertEqual(index(0, -100), wheel ? 0 : nil)
            }
        }
    }

    func testOrderedToolsUseReleaseLocationWithEitherLayout() {
        for wheel in [false, true] {
            var value = config
            value.editPanel(.finder) { $0.showWheel = wheel }
            value.setPanelTools(["ai", "path"], for: .finder)
            let engine = open(value)
            let y = origin.y + (wheel ? 216 : 50)
            let hover = engine.handleMouseMovedOrDragged(button: .middle, at: Point2D(x: origin.x - 34, y: y),
                                                         config: value, appContext: finder)
            XCTAssertEqual(hover, [.updateRadialPanelHighlight(slotIndex: 8), .consume])
            let up = engine.handleMouseUp(button: .middle, at: Point2D(x: origin.x + 34, y: y),
                                          config: value, appContext: finder)
            XCTAssertEqual(up, [.closeRadialPanel, .executeAction(actionID: "path", context: .finder), .consume])
        }
    }

    func testHiddenDirectionClearsPreviousHighlightAndNeverExecutes() {
        var value = config
        value.editPanel(.finder) { $0.hiddenSlots = [0] }
        let engine = open(value)
        let right = Point2D(x: origin.x + 100, y: origin.y)
        let up = Point2D(x: origin.x, y: origin.y - 100)
        XCTAssertEqual(engine.handleMouseMovedOrDragged(button: .middle, at: right, config: value),
                       [.updateRadialPanelHighlight(slotIndex: 2), .consume])
        XCTAssertEqual(engine.handleMouseMovedOrDragged(button: .middle, at: up, config: value),
                       [.updateRadialPanelHighlight(slotIndex: nil), .consume])
        XCTAssertEqual(engine.handleMouseUp(button: .middle, at: up, config: value), [.closeRadialPanel, .consume])
    }

    func testWheelWithoutToolsUsesOnlyWheelHeightAndCancelsAtRemovedTools() {
        var value = config
        value.setPanelTools([], for: .finder)
        let bounds = Rect2D(x: 0, y: 0, width: 1200, height: 900)
        let engine = open(value, at: Point2D(x: 500, y: 890), bounds: bounds, center: Point2D(x: 500, y: 712))
        XCTAssertEqual(engine.handleMouseUp(button: .middle, at: Point2D(x: 500, y: 822), config: value),
                       [.closeRadialPanel, .executeAction(actionID: "commands", context: .finder), .consume])
        let removed = Point2D(x: origin.x, y: origin.y + 216)
        XCTAssertEqual(open(value).handleMouseUp(button: .middle, at: removed, config: value),
                       [.closeRadialPanel, .consume])
    }

    func testStandaloneBarMirrorsAboveBottomEdgeOnLeftDisplayAndIgnoresStationaryRelease() {
        var value = config
        value.wheels[.finder] = Array(repeating: "none", count: 8)
        value.setPanelTools(["path", "ai"], for: .finder)
        let bounds = Rect2D(x: -1440, y: -200, width: 1440, height: 900)
        let press = Point2D(x: -1438, y: 696)
        let center = Point2D(x: -1364, y: 596)
        let idle = open(value, at: press, bounds: bounds, center: center)
        XCTAssertEqual(idle.handleMouseUp(button: .middle, at: press, config: value), [.closeRadialPanel, .consume])
        let engine = open(value, at: press, bounds: bounds, center: center)
        XCTAssertEqual(engine.handleMouseUp(button: .middle, at: Point2D(x: -1330, y: 646), config: value),
                       [.closeRadialPanel, .executeAction(actionID: "ai", context: .finder), .consume])
    }

    func testEmptyPanelAndReconfiguredPanelDoNotInvokeActions() {
        var value = config
        value.editPanel(.finder) { $0.showWheel = false }
        value.setPanelTools([], for: .finder)
        let empty = open(value)
        XCTAssertEqual(empty.handleMouseUp(button: .middle, at: origin, config: value), [.consume])
        XCTAssertEqual(empty.state, .idle)

        value.setPanelTools(["ai"], for: .finder)
        let active = open(value)
        value.setPanelTools(["path"], for: .finder)
        let point = Point2D(x: origin.x, y: origin.y + 50)
        XCTAssertEqual(active.handleMouseUp(button: .middle, at: point, config: value), [.closeRadialPanel, .consume])
        XCTAssertEqual(active.state, .idle)
    }
}
