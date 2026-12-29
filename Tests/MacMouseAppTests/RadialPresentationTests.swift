import MacMouseCore
import XCTest
@testable import MacMouseApp

final class RadialPresentationTests: XCTestCase {
    func testEditorStacksInRestoredWindowsWithoutRescalingWheel() {
        // 823 pt restored frame, 205 pt sidebar, 1 pt divider.
        for width in [580, 823 - 205 - 1, 640] {
            XCTAssertTrue(RadialEditorLayout(width: CGFloat(width)).stacked)
        }
        for width in [717, 964 - 205 - 1, 1060 - 205 - 1] {
            XCTAssertFalse(RadialEditorLayout(width: CGFloat(width)).stacked)
        }
        XCTAssertEqual(RadialEditorLayout.wheelWidth, CGFloat(RadialWheelMath.defaultPanelDiameter))
    }

    func testEditorColumnsFitAtEveryIntermediateWidth() {
        for width in 580...980 {
            let available = CGFloat(width)
            let metrics = RadialEditorLayout(width: available)
            let wheel = RadialEditorLayout.wheelWidth
            let inspector = RadialEditorLayout.inspectorWidth
            let content = metrics.stacked ? max(wheel, inspector) : wheel + inspector + metrics.gap
            XCTAssertLessThanOrEqual(content + metrics.inset * 2, available, "Detail width \(width)")
        }
    }

    func testEditorAllowsForFixedClipboardToolsAndFiveBrowserButtons() {
        let toolCount = 2 + PanelLayout.maxWheelTools
        XCTAssertTrue(RadialEditorLayout(width: 775, toolCount: toolCount).stacked)
        XCTAssertFalse(RadialEditorLayout(width: 866, toolCount: toolCount).stacked)
        for width in 580...980 {
            let available = CGFloat(width)
            let metrics = RadialEditorLayout(width: available, toolCount: toolCount)
            let strip = CGFloat(toolCount) * RadialWheelMath.utilityWidth
            let content = metrics.stacked ? strip : strip + RadialEditorLayout.inspectorWidth + metrics.gap
            XCTAssertLessThanOrEqual(content + metrics.inset * 2, available)
        }
    }

    func testToolbarCentersAndCaptionsAgreeWithGestureEngineForEveryLayout() {
        let browser = MacMouseConfiguration.default.forBrowserWindow([
            BrowserTool("Notion Web Clipper"), BrowserTool("Obsidian Web Clipper")
        ]).panelLayout(for: .browser)
        let directions = MacMouseConfiguration.default.wheelSlots(for: .finder)
        let full = PanelLayout(slots: directions, tools: ["record", "ai", "clipboard"])
        let strip = PanelLayout(slots: [], tools: ["record", "ai", "clipboard"])
        for layout in [browser, full, strip] {
            let center = Point2D(x: layout.panelSize.width / 2, y: layout.centerOffset)
            let top = layout.hasWheel ? RadialWheelMath.defaultPanelDiameter + Double(PanelLayout.wheelToolGap) : 0
            XCTAssertEqual(Double(layout.panelSize.height), top + RadialWheelMath.utilityHeight)
            let left = center.x - Double(layout.tools.count) * RadialWheelMath.utilityWidth / 2
            for (index, id) in layout.tools.enumerated() {
                let point = Point2D(x: left + (Double(index) + 0.5) * RadialWheelMath.utilityWidth,
                                    y: top + RadialWheelMath.utilityHeight / 2)
                let hit = RadialWheelMath.actionIndex(from: center, to: point, layout: layout)
                XCTAssertEqual(hit, layout.slots.count + index)
                let expected = ActionCatalog.descriptor(for: id, customActions: [:]).title
                XCTAssertEqual(layout.toolbarTitle(at: hit, actions: [:]), expected)
                if id == "record" {
                    XCTAssertEqual(layout.toolbarTitle(at: hit, actions: [:], recording: true), "停止录屏")
                }
            }
            for miss: Int? in [nil, 0, layout.slots.count - 1, layout.slots.count + layout.tools.count] {
                XCTAssertNil(layout.toolbarTitle(at: miss, actions: [:]))
            }
        }
    }
}
