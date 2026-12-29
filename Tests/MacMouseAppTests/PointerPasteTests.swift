import AppKit
import XCTest
@testable import MacMouseApp

final class PointerPasteTests: XCTestCase {
    @MainActor
    func testHitTestingStopsAtSecureDisabledAndReadOnlyControls() {
        func allows(_ role: String, _ subrole: String? = nil, enabled: Bool? = true,
                    editable: Bool? = nil, protected: Bool = false) -> Bool? {
            BasketPaste.permitsInput(role: role, subrole: subrole, enabled: enabled,
                                     editable: editable, protected: protected)
        }
        XCTAssertEqual(allows("AXTextField"), true)
        XCTAssertEqual(allows("AXTextArea"), true)
        XCTAssertEqual(allows("AXGroup", editable: true), true)
        XCTAssertEqual(allows("AXStaticText"), false, "May look for an enclosing input")
        XCTAssertNil(allows("AXTextField", "AXSecureTextField", editable: true))
        XCTAssertNil(allows("AXPasswordField", editable: true))
        XCTAssertNil(allows("AXGroup", protected: true))
        XCTAssertNil(allows("AXTextArea", enabled: false))
        XCTAssertNil(allows("AXTextField", editable: false))
        XCTAssertNil(allows("AXButton"))
        XCTAssertNil(allows("AXWindow"))
    }

    @MainActor
    func testPointerWinsOverCaretButNotOriginalSelection() {
        let selected = CFRange(location: 9, length: 4)
        let cursor = CFRange(location: 9, length: 0)
        XCTAssertEqual(BasketPaste.caret(wasFocused: true, selection: selected, hit: 3, count: 13), .preserve)
        XCTAssertEqual(BasketPaste.caret(wasFocused: true, selection: cursor, hit: 3, count: 13), .insert(3))
        XCTAssertEqual(BasketPaste.caret(wasFocused: true, selection: cursor, hit: nil, count: 13), .preserve)
        XCTAssertEqual(BasketPaste.caret(wasFocused: false, selection: selected, hit: 3, count: 13), .insert(3))
        XCTAssertEqual(BasketPaste.caret(wasFocused: false, selection: selected, hit: nil, count: 13), .unavailable)
        XCTAssertEqual(BasketPaste.caret(wasFocused: false, selection: nil, hit: nil, count: 0), .preserve)
    }

    @MainActor
    func testFinderFileNameDoesNotTurnAnAttachmentIntoText() {
        XCTAssertTrue(BasketPaste.declaresText([.string, .rtf]))
        XCTAssertFalse(BasketPaste.declaresText([.fileURL, .string]))
        XCTAssertFalse(BasketPaste.declaresText([.png]))
    }

    @MainActor
    func testMissingInputKeepsTheChosenCopyAndOffersMouseFallback() throws {
        let board = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: board)
        defer { history.shutdown(); board.releaseGlobally() }
        history.setEnabled(true)
        board.clearContents()
        XCTAssertTrue(board.setString("original", forType: .string))
        history.recordChanges()
        let original = try XCTUnwrap(history.results.first)
        board.clearContents()
        XCTAssertTrue(board.setString("new", forType: .string))
        history.recordChanges()
        var notices = [String]()
        history.onFeedback = { notices.append($0) }
        history.copy(original, paste: true)
        XCTAssertEqual(board.string(forType: .string), "original")
        XCTAssertEqual(notices, [BasketPaste.manualPaste])
        let stamp = board.changeCount
        history.copy(original, paste: true)
        XCTAssertEqual(board.changeCount, stamp, "A replaced row must not paste again")
        XCTAssertEqual(notices.count, 1)
    }
}
