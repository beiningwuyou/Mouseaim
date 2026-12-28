import AppKit
import XCTest
@testable import MacMouseApp

/// Text presentation and geometry. No panel, model request or selection access.
final class AIPanelLayoutTests: XCTestCase {
    @MainActor
    func testStreamingAppendsOnlyNewTextAndFormatsTheIdenticalFinalSource() async {
        var result = AIResultText()
        let text = NSMutableAttributedString()
        XCTAssertTrue(result.update("**停输", streaming: true, in: text))
        let marker = NSAttributedString.Key("test-marker")
        text.addAttribute(marker, value: true, range: NSRange(location: 0, length: 1))
        let source = "**停输** `300 ms` 后查询。"
        XCTAssertTrue(result.update(source, streaming: true, in: text))
        XCTAssertEqual(text.string, source)
        XCTAssertNotNil(text.attribute(marker, at: 0, effectiveRange: nil))
        XCTAssertFalse(result.update(source, streaming: true, in: text))
        XCTAssertTrue(result.update(source, streaming: false, in: text))
        XCTAssertEqual(text.string, "停输 300 ms 后查询。")
        XCTAssertFalse(result.streaming)
        XCTAssertFalse(result.update(source, streaming: false, in: text))
    }

    @MainActor
    func testStreamingHandlesSplitGraphemesAndRevisedText() async {
        var result = AIResultText()
        let text = NSMutableAttributedString()
        for part in ["👍", "👍🏻", "👍🏻 e", "👍🏻 e\u{301}", "修订后的正文"] {
            XCTAssertTrue(result.update(part, streaming: true, in: text))
            XCTAssertTrue(text.string.utf8.elementsEqual(part.utf8))
        }
        XCTAssertTrue(result.update("## 最终正文", streaming: false, in: text))
        XCTAssertEqual(text.string, "最终正文")
    }

    @MainActor
    func testShortDraftAndShortResultStayCompact() async {
        let width = AIPanelLayout.width
        XCTAssertEqual(AIPanelLayout.height(input: "", result: "", expanded: false, feedback: false, width: width),
                       AIPanelLayout.compactHeight)
        let long = String(repeating: "一段原文。\n", count: 100)
        let condensed = AIPanelLayout.height(input: long, result: "简短结果", expanded: false, feedback: false, width: width)
        let expanded = AIPanelLayout.height(input: long, result: "简短结果", expanded: true, feedback: false, width: width)
        XCTAssertEqual(condensed, AIPanelLayout.compactHeight)
        XCTAssertGreaterThan(expanded, condensed)
        let note = AIPanelLayout.height(input: long, result: "简短结果", expanded: false, feedback: true, width: width)
        XCTAssertGreaterThan(note, condensed)
    }

    @MainActor
    func testLongTextIsBoundedAndWrapsToTheAvailableWidth() async {
        let text = String(repeating: "先说明目标，再写预期行为和验收步骤。", count: 12)
        let wide = AIPanelLayout.height(input: text, result: "", expanded: false, feedback: false, width: 488)
        let narrow = AIPanelLayout.height(input: text, result: "", expanded: false, feedback: false, width: 330)
        XCTAssertGreaterThan(narrow, wide)
        let long = String(repeating: text, count: 100)
        let max = AIPanelLayout.height(input: long, result: long, expanded: true, feedback: true, width: 488)
        XCTAssertEqual(max, AIPanelLayout.maximumHeight)
    }

    @MainActor
    func testTextDrivesWidthAndCollapsedResultDoesNotMeasureHiddenOriginal() async {
        let short = AIPanelLayout.size(input: "选中文段", result: "")
        XCTAssertEqual(short, NSSize(width: 420, height: 132))
        let long = String(repeating: "描述工作范围、限制和预期结果。\n", count: 40)
        let reading = AIPanelLayout.size(input: "", result: long)
        XCTAssertEqual(reading.width, AIPanelLayout.maximumWidth)
        XCTAssertGreaterThan(reading.height, short.height)
        XCTAssertLessThanOrEqual(reading.height, AIPanelLayout.maximumHeight)
        XCTAssertEqual(AIPanelLayout.size(input: long, result: "简短结果"), short)
        XCTAssertGreaterThan(AIPanelLayout.size(input: long, result: "简短结果", expanded: true).width, short.width)
        XCTAssertEqual(AIPanelLayout.size(input: long, result: "", availableWidth: 360).width, 360)
    }

    @MainActor
    func testPlacementAvoidsPointerAndSelectionOnOffsetDisplays() async {
        let display = NSRect(x: -1440, y: 60, width: 1440, height: 830)
        let point = NSPoint(x: -750, y: 450)
        let selection = NSRect(x: -1100, y: 320, width: 670, height: 210)
        let size = AIPanelLayout.size(input: "文段", result: "")
        let panel = AIPanelLayout.placement(near: point, avoiding: selection, size: size, in: display)
        XCTAssertTrue(display.insetBy(dx: 12, dy: 12).contains(panel))
        XCTAssertFalse(panel.contains(point))
        XCTAssertFalse(panel.intersects(selection))
        let edge = NSPoint(x: -8, y: 70)
        let cornerPanel = AIPanelLayout.placement(near: edge, avoiding: nil, size: size, in: display)
        XCTAssertTrue(display.insetBy(dx: 12, dy: 12).contains(cornerPanel))
        XCTAssertFalse(cornerPanel.contains(edge))
    }

    @MainActor
    func testLongResponseUsesScrollingBeforeCoveringCentralPointer() async {
        let display = NSRect(x: 0, y: 0, width: 960, height: 700)
        let point = NSPoint(x: 480, y: 350)
        let size = NSSize(width: AIPanelLayout.maximumWidth, height: AIPanelLayout.maximumHeight)
        let panel = AIPanelLayout.placement(near: point, avoiding: nil, size: size, in: display)
        XCTAssertFalse(panel.contains(point))
        XCTAssertLessThan(panel.height, size.height)
        XCTAssertGreaterThanOrEqual(panel.height, AIPanelLayout.compactHeight)
        XCTAssertTrue(display.insetBy(dx: 12, dy: 12).contains(panel))
    }

    @MainActor
    func testResizePreservesDraggedTopEdgeAndClampsAtScreenEdges() async {
        let display = NSRect(x: -1440, y: 60, width: 1440, height: 830)
        let anchor = NSPoint(x: -1000, y: 745)
        let short = AIPanelLayout.frame(anchor: anchor, height: AIPanelLayout.compactHeight, in: display)
        let tall = AIPanelLayout.frame(anchor: anchor, height: 440, in: display)
        XCTAssertEqual(short.minX, tall.minX)
        XCTAssertEqual(short.maxY, tall.maxY)
        let bottomRight = AIPanelLayout.frame(anchor: NSPoint(x: -60, y: 100), height: 450, in: display)
        XCTAssertTrue(display.insetBy(dx: 12, dy: 12).contains(bottomRight))
        let tiny = NSRect(x: 0, y: 0, width: 430, height: 390)
        let shrunk = AIPanelLayout.frame(anchor: .zero, height: 500, in: tiny)
        XCTAssertEqual(shrunk, tiny.insetBy(dx: 12, dy: 12))
    }
}
