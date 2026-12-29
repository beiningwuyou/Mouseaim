import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

@MainActor
private struct ExcerptFixture {
    let board = NSPasteboard.withUniqueName()
    let basket: FileBasketController

    init() {
        basket = FileBasketController(pasteboard: board, showWindows: false)
        board.clearContents()
        board.setString("原剪贴板", forType: .string)
    }

    func finish() async throws {
        for _ in 0..<200 where basket.collecting || basket.readingText {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(basket.collecting || basket.readingText)
    }

    func assertText(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(board.pasteboardItems?.count, 1, file: file, line: line)
        XCTAssertEqual(board.string(forType: .string), expected, file: file, line: line)
        let attachments: [NSPasteboard.PasteboardType] = [.fileURL, .init("public.url"), .rtf, .html]
        XCTAssertNil(board.availableType(from: attachments), file: file, line: line)
        XCTAssertEqual(ClipboardHistory.readContent(from: board), .text(expected), file: file, line: line)
    }

    func end() {
        basket.shutdown()
        board.releaseGlobally()
    }
}

final class BasketExcerptTests: XCTestCase {
    @MainActor
    func testBasketCopyButtonAndTileMenuPasteIntoAnAppKitEditorWithoutAttachments() async throws {
        _ = NSApplication.shared
        let f = ExcerptFixture()
        defer { f.end() }
        f.basket.addText("第一段文字")
        f.basket.addText("第二段文字")
        try await f.finish()
        let panel = BasketPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.basket = f.basket
        let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "c",
            charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
        let stamp = f.board.changeCount
        XCTAssertFalse(panel.performKeyEquivalent(with: key))
        XCTAssertEqual(f.board.changeCount, stamp)
        f.basket.copyAll()
        let editor = NSTextView()
        editor.isRichText = true
        XCTAssertTrue(editor.readSelection(from: f.board))
        XCTAssertEqual(editor.string, "第一段文字\n\n第二段文字")
        XCTAssertFalse(editor.attributedString().containsAttachments)

        let tile = BasketDragSource()
        tile.basket = f.basket
        tile.item = f.basket.contents.items.last
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try XCTUnwrap(tile.menu(for: event))
        let command = try XCTUnwrap(menu.item(withTitle: "复制文本"))
        let action = try XCTUnwrap(command.action)
        XCTAssertTrue(NSApplication.shared.sendAction(action, to: command.target, from: command))
        f.assertText("第二段文字")
        f.basket.onPasteRequest = { XCTFail("剪贴板变动后不能自动粘贴") }
        f.board.clearContents()
        f.board.setString("外部新内容", forType: .string)
        f.basket.pasteAll()
        XCTAssertTrue(f.basket.requiresRecopy)
        f.assertText("外部新内容")
        f.basket.recopy()
        f.assertText("第二段文字")
        XCTAssertTrue(f.basket.selection.isEmpty)
        f.basket.clear()
        f.assertText("第二段文字")
    }

    @MainActor
    func testWebExcerptsCopyFullTextInGestureOrderForAllSubsetAndSingle() async throws {
        let f = ExcerptFixture()
        defer { f.end() }
        let first = "  第一段\n\t" + String(repeating: "文章正文", count: 30) + " 🧑‍💻\n"
        let excerpts = [first, "第二段", "第三段\n保留换行。", "第四段"]
        let stamp = f.board.changeCount
        let tokens = excerpts.map { _ in f.basket.beginCollection() }
        for index in [2, 1, 3, 0] {
            f.basket.finishCollection(tokens[index], web: .text(excerpts[index]))
        }
        try await f.finish()
        XCTAssertEqual(f.board.changeCount, stamp)
        let items = f.basket.contents.items
        guard items.count == 4 else { return XCTFail("未收齐四段摘录") }
        f.basket.copyAll()
        f.assertText(excerpts.joined(separator: "\n\n"))
        f.basket.toggleSelection(items[2])
        f.basket.toggleSelection(items[0])
        f.basket.copyAll()
        f.assertText(first + "\n\n" + excerpts[2])
        f.basket.toggleSelection(items[2])
        f.basket.copyAll()
        f.assertText(first)

        f.basket.clearSelection()
        f.basket.copyTextContents()
        try await f.finish()
        f.assertText(excerpts.joined(separator: "\n\n"))
    }

    @MainActor
    func testDirectTextPasteFollowsSelectionButNeverOverwritesANewerCopy() async throws {
        let f = ExcerptFixture()
        defer { f.end() }
        var pasted: [String] = []
        let board = f.board
        f.basket.onPasteRequest = { pasted.append(board.string(forType: .string) ?? "") }
        f.basket.addFromClipboard()
        f.basket.addText("第二段")
        try await f.finish()
        XCTAssertEqual(f.basket.pasteLabel, "粘贴文本")
        XCTAssertFalse(f.basket.requiresRecopy)
        f.basket.pasteAll()
        XCTAssertEqual(pasted, ["原剪贴板\n\n第二段"])
        let last = try XCTUnwrap(f.basket.contents.items.last)
        f.basket.toggleSelection(last)
        XCTAssertFalse(f.basket.requiresRecopy)
        f.basket.pasteAll()
        XCTAssertEqual(pasted, ["原剪贴板\n\n第二段", "第二段"])
        f.assertText("第二段")

        f.basket.copyAll()
        board.clearContents()
        board.setString("其他应用的新内容", forType: .string)
        let stamp = board.changeCount
        f.basket.pasteAll()
        XCTAssertTrue(f.basket.isError)
        XCTAssertEqual(pasted.count, 2)
        XCTAssertEqual(board.changeCount, stamp)
        f.assertText("其他应用的新内容")
    }

    @MainActor
    func testFilesAndMixedBatchesKeepFileSemanticsWhileExcerptsCanOptIntoFiles() async throws {
        let f = ExcerptFixture()
        defer { f.end() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("文本-\(UUID().uuidString).txt")
        try Data("真实文件".utf8).write(to: file, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: file) }
        f.basket.finishCollection(f.basket.beginCollection(), web: .text("网页摘录"))
        f.basket.collect([file])
        try await f.finish()
        let excerpt = try XCTUnwrap(f.basket.contents.items.first)
        f.basket.copyAll()
        XCTAssertEqual(ClipboardHistory.readContent(from: f.board), .files([excerpt.url, file]))
        f.basket.copyTextContents()
        try await f.finish()
        f.assertText("网页摘录\n\n--- \(file.path) ---\n真实文件")
        f.basket.setSelection([file.path])
        f.basket.copyAll()
        XCTAssertEqual(ClipboardHistory.readContent(from: f.board), .files([file]))
        f.basket.setSelection([excerpt.id])
        f.basket.copyAll()
        f.assertText("网页摘录")
        f.basket.copyFiles()
        XCTAssertEqual(ClipboardHistory.readContent(from: f.board), .files([excerpt.url]))
        XCTAssertEqual(f.basket.pasteLabel, "粘贴文件")
        f.basket.clearSelection()
        f.basket.setSelection([excerpt.id])
        XCTAssertEqual(f.basket.pasteLabel, "粘贴文本")
        f.basket.copyAll()
        f.assertText("网页摘录")
    }
}
