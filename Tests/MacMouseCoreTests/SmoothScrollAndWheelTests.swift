import XCTest
@testable import MacMouseCore

final class SmoothScrollAndWheelTests: XCTestCase {
    private let safariApp = AppExecutionContext(bundleIdentifier: "com.apple.Safari", appName: "Safari")

    func testContinuousTrackpadScrollAlwaysPassesThrough() {
        let engine = SmoothScrollEngine()
        let config = MacMouseConfiguration.default

        let decision = engine.ingest(ScrollInput(deltaY: -12, isContinuous: true), config: config, appContext: safariApp)
        XCTAssertEqual(decision, .passThrough)
        XCTAssertFalse(engine.isAnimating)
    }

    func testDiscreteMouseWheelSmoothDecayAndDirectionFlip() {
        let engine = SmoothScrollEngine()
        var config = MacMouseConfiguration.default
        config.preferences.smoothScroll = true
        config.preferences.scrollSpeed = 50
        config.preferences.scrollInertia = 40
        config.preferences.reverseScroll = false

        XCTAssertEqual(
            engine.ingest(ScrollInput(deltaY: 1, isContinuous: false), config: config, appContext: safariApp),
            .enqueueSmooth
        )
        XCTAssertTrue(engine.isAnimating)

        var totalEmitted = 0.0
        var frames = 0
        while let step = engine.step(inertia: config.preferences.scrollInertia) {
            totalEmitted += step.deltaY
            frames += 1
            XCTAssertLessThan(frames, 120, "Scroll animation should converge cleanly without infinite drift")
        }
        XCTAssertGreaterThan(frames, 3)
        XCTAssertEqual(totalEmitted, 28.0, accuracy: 0.5)
        XCTAssertFalse(engine.isAnimating)

        // Reverse scroll direction flips sign cleanly
        config.preferences.reverseScroll = true
        _ = engine.ingest(ScrollInput(deltaY: 1, isContinuous: false), config: config, appContext: safariApp)
        let firstFlipped = engine.step(inertia: config.preferences.scrollInertia)
        XCTAssertNotNil(firstFlipped)
        XCTAssertLessThan(firstFlipped!.deltaY, 0)
    }

    func testScrollDisabledByAppRulePassesThrough() {
        let engine = SmoothScrollEngine()
        var config = MacMouseConfiguration.default
        config.rules[0].scrollEnabled = false

        let finder = AppExecutionContext(bundleIdentifier: "com.apple.finder", appName: "访达")
        XCTAssertEqual(
            engine.ingest(ScrollInput(deltaY: 2, isContinuous: false), config: config, appContext: finder),
            .passThrough
        )
    }

    func testRadialWheelAllEightDirectionsAndDeadzone() {
        let origin = Point2D(x: 400, y: 400)
        // Center deadzone -> nil
        XCTAssertNil(RadialWheelMath.slotIndex(from: origin, to: Point2D(x: 410, y: 410)))

        // 8 sectors clockwise starting from top (0)
        let vectors: [(Double, Double, Int)] = [
            (0, -120, 0),    // 正上方
            (90, -90, 1),    // 右上方
            (120, 0, 2),     // 正右方
            (90, 90, 3),     // 右下方
            (0, 120, 4),     // 正下方
            (-90, 90, 5),    // 左下方
            (-120, 0, 6),    // 正左方
            (-90, -90, 7)    // 左上方
        ]
        for (dx, dy, expected) in vectors {
            let slot = RadialWheelMath.slotIndex(from: origin, to: Point2D(x: origin.x + dx, y: origin.y + dy))
            XCTAssertEqual(slot, expected, "Vector (\(dx), \(dy)) should map to slot \(expected)")
        }
    }

    func testShortcutParserRoundTrip() {
        let parsed = ShortcutParser.parse("kbd-⌘⇧S")
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.keyCode, 0x01)
        XCTAssertEqual(parsed?.modifiers, [.command, .shift])
        XCTAssertEqual(parsed?.display, "⇧⌘S")

        let arrow = ShortcutParser.parse("⌃←")
        XCTAssertEqual(arrow?.keyCode, 0x7B)
        XCTAssertEqual(arrow?.modifiers, [.control])
        XCTAssertNil(ShortcutParser.parse(""))
    }
}
