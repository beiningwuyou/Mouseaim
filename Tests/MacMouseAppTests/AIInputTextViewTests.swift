import AppKit
import XCTest
@testable import MacMouseApp

final class AIInputTextViewTests: XCTestCase {
    @MainActor
    func testPastingAFileImportsItsBodyWithoutSubmittingOrInsertingItsPath() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("README.md")
        let body = "# 项目说明\n周五前交付测试版。"
        try Data(body.utf8).write(to: url)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }

        for plainFallback in [false, true] {
            board.clearContents()
            let session = AISession()
            let scroll = AIInputTextView.scrollableTextView()
            let editor = try XCTUnwrap(scroll.documentView as? AIInputTextView)
            editor.isRichText = false
            editor.session = session
            XCTAssertTrue(editor.acceptableDragTypes.contains(.fileURL))
            if plainFallback {
                let item = NSPasteboardItem()
                XCTAssertTrue(item.setString(url.absoluteString, forType: .fileURL))
                XCTAssertTrue(item.setString(url.path, forType: .string))
                XCTAssertTrue(board.writeObjects([item]))
                XCTAssertTrue(editor.readSelection(from: board, type: .string))
            } else {
                XCTAssertTrue(board.writeObjects([url as NSURL]))
                XCTAssertTrue(editor.readSelection(from: board))
            }
            for _ in 0..<200 where session.running || session.input.isEmpty {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(session.input, body)
            XCTAssertFalse(editor.string.contains(url.path))
            XCTAssertFalse(session.running)
            XCTAssertFalse(session.canReplace)
            XCTAssertNil(session.review)
            XCTAssertTrue(session.result.isEmpty)
        }

        // The same path pasted as plain text is literal, even when it exists.
        board.clearContents()
        XCTAssertTrue(board.setString(url.path, forType: .string))
        let session = AISession()
        let scroll = AIInputTextView.scrollableTextView()
        let editor = try XCTUnwrap(scroll.documentView as? AIInputTextView)
        editor.isRichText = false
        editor.session = session
        XCTAssertTrue(editor.readSelection(from: board))
        XCTAssertEqual(editor.string, url.path)
        XCTAssertTrue(session.input.isEmpty)
        XCTAssertFalse(session.running)
    }

    @MainActor
    func testReadOnlyEditorRejectsFilesWithoutInsertingPaths() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(board.writeObjects([URL(fileURLWithPath: "/tmp/README.md") as NSURL]))
        let session = AISession()
        let editor = AIInputTextView()
        editor.session = session
        editor.isEditable = false
        editor.string = "保留内容"
        XCTAssertFalse(editor.readSelection(from: board))
        XCTAssertFalse(editor.readSelection(from: board, type: .fileURL))
        XCTAssertEqual(editor.string, "保留内容")
        XCTAssertTrue(session.input.isEmpty)
        XCTAssertFalse(session.running)
    }
}
