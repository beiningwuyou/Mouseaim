import AppKit
import XCTest
@testable import MacMouseApp

/// A private pasteboard and a detached native editor. Never post real events.
final class AIReplacementTests: XCTestCase {
    @MainActor
    func testCodexPasteReplacesOnlyTheSelectionAndPreservesClipboard() async throws {
        XCTAssertTrue(AITextBridge.needsPaste("com.openai.codex"))
        XCTAssertFalse(AITextBridge.needsPaste("com.openai.codex.other"))
        XCTAssertFalse(AITextBridge.needsPaste("com.apple.TextEdit"))
        XCTAssertFalse(AITextBridge.needsPaste(nil))
        let board = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: board)
        defer { history.shutdown(); board.releaseGlobally() }
        XCTAssertTrue(board.setString("先前复制", forType: .string))
        history.setEnabled(true)
        let bridge = AITextBridge(pasteboard: board)
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 350, height: 60))
        editor.isRichText = false
        editor.string = "前缀🪐选中的文段后缀"
        let original = (editor.string as NSString).range(of: "选中的文段")
        editor.setSelectedRange(original)
        var checks = 0, writes = 0
        let text = "新的句子。🔭"
        try await bridge.commit(text, viaPaste: true) {
            checks += 1
            XCTAssertEqual(editor.selectedRange(), original)
        } write: {
            writes += 1
            history.recordChanges()
            XCTAssertTrue(editor.readSelection(from: board, type: .string))
        } confirmed: {
            editor.string == "前缀🪐新的句子。🔭后缀"
        }
        history.recordChanges()
        XCTAssertTrue(history.results.isEmpty)
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(board.string(forType: .string), "先前复制")
    }

    @MainActor
    func testFalseSuccessLeavesResultForManualCopyAndNeverRetries() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bridge = AITextBridge(pasteboard: board)
        let originalChange = board.changeCount
        var writes = 0
        do {
            try await bridge.commit("新句子", viaPaste: false, checkSource: {}, write: { writes += 1 },
                                    confirmed: { false })
            XCTFail("An accepted write is not proof of an actual edit")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("未确认"))
        }
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(board.changeCount, originalChange)
    }

    @MainActor
    func testDelayedEditorAcknowledgmentDoesNotCauseASecondPasteOrUndoANewCopy() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bridge = AITextBridge(pasteboard: board)
        XCTAssertTrue(board.setString("旧", forType: .string))
        var writes = 0, reads = 0
        try await bridge.commit("整理后的文字", viaPaste: true, checkSource: {}) {
            writes += 1
            XCTAssertEqual(board.string(forType: .string), "整理后的文字")
        } confirmed: {
            reads += 1
            if reads == 1 {
                board.clearContents()
                XCTAssertTrue(board.setString("更新的内容", forType: .string))
                return false
            }
            return true
        }
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(board.string(forType: .string), "更新的内容")
    }

    @MainActor
    func testChangedFocusOrSelectionBeforeEitherCheckAbortsWithoutWriting() async throws {
        for failure in [1, 2] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let bridge = AITextBridge(pasteboard: board)
            XCTAssertTrue(board.setString("保留剪贴板", forType: .string))
            let stamp = board.changeCount
            var checks = 0
            do {
                try await bridge.commit("新句子", viaPaste: true) {
                    checks += 1
                    if checks == failure { throw CocoaError(.userCancelled) }
                } write: { XCTFail("Never edit after losing the original selection") }
                  confirmed: { XCTFail(); return true }
                XCTFail()
            } catch {
                XCTAssertEqual(checks, failure)
                if failure == 1 { XCTAssertEqual(board.changeCount, stamp) }
                XCTAssertEqual(board.string(forType: .string), "保留剪贴板")
            }
        }
    }

    @MainActor
    func testCancelledBeforeFocusReturnsDoesNotTouchClipboardOrTarget() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let bridge = AITextBridge(pasteboard: board)
        let stamp = board.changeCount
        let task = Task { @MainActor in
            try await bridge.commit("新句子", viaPaste: true, checkSource: { XCTFail() },
                                    write: { XCTFail() }, confirmed: { XCTFail(); return true })
        }
        task.cancel()
        do { try await task.value; XCTFail() } catch is CancellationError {}
        XCTAssertEqual(stamp, board.changeCount)
    }

    func testCheckOnlyASingleExactRangeAndContents() {
        let range = CFRange(location: 5, length: 2)
        XCTAssertTrue(AITextBridge.matches(range, "原文", range, "原文"))
        XCTAssertFalse(AITextBridge.matches(.init(location: 6, length: 2), "原文", range, "原文"))
        XCTAssertFalse(AITextBridge.matches(range, "不同", range, "原文"))
        // Even canonical equivalents can have different underlying scalar sequences.
        XCTAssertFalse(AITextBridge.matches(range, "a\u{301}", range, "a\u{341}"))
        let span = AITextBridge.insertedRange(start: 5, text: "好🌙", selection: .init(location: 8, length: 0))
        XCTAssertEqual(span?.location, 5)
        XCTAssertEqual(span?.length, 3)
        XCTAssertNotNil(AITextBridge.insertedRange(start: 5, text: "好🌙", selection: .init(location: 5, length: 3)))
        XCTAssertNil(AITextBridge.insertedRange(start: 5, text: "好🌙", selection: range))
        XCTAssertNil(AITextBridge.insertedRange(start: 5, text: "好", selection: range))
        XCTAssertNil(AITextBridge.insertedRange(start: Int.max, text: "好", selection: range))
    }
}
