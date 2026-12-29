import AppKit
import XCTest
@testable import MacMouseApp

/// Exercise the real text layout and viewport without presenting a window.
@MainActor
final class AIResultScrollTests: XCTestCase {
    private let preview = String(repeating: "第一段文字。\n", count: 36)
    private var answer: String { preview + String(repeating: "第二段**重点**。\n", count: 40) }

    private func makeEditor() throws -> (NSScrollView, NSTextView) {
        _ = NSApplication.shared
        let scroll = NSTextView.scrollableTextView()
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.frame.size = NSSize(width: AIPanelLayout.width, height: 100)
        let editor = try XCTUnwrap(scroll.documentView as? NSTextView)
        editor.isEditable = false
        return (scroll, editor)
    }

    func testStreamFollowsNewTextThenOpensFormattedAnswerAtStartAfterResize() async throws {
        let (scroll, editor) = try makeEditor()
        var result = AIResultText()
        editor.isSelectable = false
        result.display(preview, streaming: true, in: editor)
        scroll.layoutSubtreeIfNeeded()
        let firstOffset = scroll.documentVisibleRect.minY
        XCTAssertGreaterThan(firstOffset, 0)
        result.display(answer, streaming: true, in: editor)
        scroll.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(scroll.documentVisibleRect.minY, firstOffset)
        XCTAssertEqual(scroll.documentVisibleRect.maxY, editor.bounds.maxY, accuracy: 2)

        editor.isSelectable = true
        result.display(answer, streaming: false, in: editor)
        scroll.frame.size = NSSize(width: AIPanelLayout.maximumWidth, height: 312)
        scroll.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(editor.bounds.height, scroll.documentVisibleRect.height)
        XCTAssertEqual(scroll.documentVisibleRect.minY, 0, accuracy: 1)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 0, length: 0))
    }

    func testReadingEarlierTextIsNotInterruptedByMoreTextOrCompletion() async throws {
        let (scroll, editor) = try makeEditor()
        var result = AIResultText()
        editor.isSelectable = false
        result.display(preview, streaming: true, in: editor)
        scroll.layoutSubtreeIfNeeded()
        editor.scroll(NSPoint(x: 0, y: 100))

        result.display(answer, streaming: true, in: editor)
        scroll.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(scroll.documentVisibleRect.minY, 0)
        XCTAssertLessThan(scroll.documentVisibleRect.maxY, editor.bounds.midY)
        editor.isSelectable = true
        result.display(answer, streaming: false, in: editor)
        scroll.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(scroll.documentVisibleRect.minY, 0)
        XCTAssertLessThan(scroll.documentVisibleRect.maxY, editor.bounds.midY)
        XCTAssertFalse(editor.string.contains("**"))
    }

    func testUnchangedResultKeepsScrollAndSelectionUntilNewNonStreamingAnswer() async throws {
        let (scroll, editor) = try makeEditor()
        var result = AIResultText()
        result.display(preview, streaming: false, markdown: false, in: editor)
        scroll.layoutSubtreeIfNeeded()
        editor.setSelectedRange(NSRange(location: 42, length: 3))
        editor.scroll(NSPoint(x: 0, y: 100))
        let offset = scroll.documentVisibleRect.minY
        XCTAssertGreaterThan(offset, 0)
        result.display(preview, streaming: false, markdown: false, in: editor)
        XCTAssertEqual(scroll.documentVisibleRect.minY, offset)
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 42, length: 3))
        result.display(answer, streaming: false, markdown: false, in: editor)
        scroll.layoutSubtreeIfNeeded()
        XCTAssertEqual(scroll.documentVisibleRect.minY, 0, accuracy: 1)
        XCTAssertEqual(editor.string, answer)
    }
}
