import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

/// All tests operate on disposable, named pasteboards without posting events.
final class TemporaryTextPasteTests: XCTestCase {
    @MainActor
    func testRestoresAllItemsAndRepresentationsWithoutRecordingTheTemporaryText() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let rich = NSPasteboardItem()
        XCTAssertTrue(rich.setString("原文", forType: .string))
        XCTAssertTrue(rich.setData(Data(#"{\rtf1 example}"#.utf8), forType: .rtf))
        XCTAssertTrue(rich.setString("<p>原文</p>", forType: .html))
        let image = NSPasteboardItem()
        XCTAssertTrue(image.setData(Data([1, 2, 3]), forType: .png))
        let url = URL(fileURLWithPath: "/tmp/placeholder-only.png")
        board.clearContents()
        XCTAssertTrue(board.writeObjects([rich, image, url as NSURL]))
        let original = try XCTUnwrap(board.pasteboardItems)
        let types = original.map(\.types)
        let bytes = try original.map { item in try item.types.map { try XCTUnwrap(item.data(forType: $0)) } }
        let previous = board.changeCount
        let paste = try TemporaryTextPaste(pasteboard: board, text: "🐾\n整理结果")
        XCTAssertTrue(paste.isCurrent)
        XCTAssertEqual(board.string(forType: .string), "🐾\n整理结果")
        XCTAssertNil(board.data(forType: .html))
        XCTAssertNil(ClipboardHistory.readContent(from: board))
        XCTAssertTrue(TemporaryTextPaste.isTemporary(board, change: board.changeCount))
        XCTAssertNil(TemporaryTextPaste.previousChange(for: board, change: board.changeCount))
        paste.restore()
        let restored = board.changeCount
        XCTAssertFalse(paste.isCurrent)
        XCTAssertFalse(TemporaryTextPaste.isTemporary(board, change: restored))
        XCTAssertEqual(TemporaryTextPaste.previousChange(for: board, change: restored), previous)
        let items = try XCTUnwrap(board.pasteboardItems)
        XCTAssertEqual(items.map(\.types), types)
        XCTAssertEqual(try items.map { item in try item.types.map { try XCTUnwrap(item.data(forType: $0)) } }, bytes)
        paste.restore()
        XCTAssertEqual(board.changeCount, restored)
    }

    @MainActor
    func testEmptyBoardAndRepeatedPaste() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for _ in 0..<2 {
            let paste = try TemporaryTextPaste(pasteboard: board, text: "一次")
            XCTAssertThrowsError(try TemporaryTextPaste(pasteboard: board, text: "不得嵌套"))
            XCTAssertTrue(paste.isCurrent)
            paste.restore()
            XCTAssertEqual(board.pasteboardItems?.count, 0)
        }
    }

    @MainActor
    func testNewCopyWinsEvenIfItsTextMatches() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        XCTAssertTrue(board.setString("原有的内容", forType: .string))
        let paste = try TemporaryTextPaste(pasteboard: board, text: "结果")
        board.clearContents()
        XCTAssertTrue(board.setString("结果", forType: .string))
        let change = board.changeCount
        XCTAssertFalse(paste.isCurrent)
        paste.restore()
        XCTAssertEqual(board.changeCount, change)
        XCTAssertEqual(board.string(forType: .string), "结果")
        XCTAssertNil(TemporaryTextPaste.previousChange(for: board, change: change))
    }

    @MainActor
    func testInPlaceChangesToTokenOrTextInvalidateOwnership() async throws {
        for type in [NSPasteboard.PasteboardType("local.macmouse.app.temporary-text-paste"), .string] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let paste = try TemporaryTextPaste(pasteboard: board, text: "结果")
            let change = board.changeCount
            XCTAssertTrue(board.setString("已改变", forType: type))
            XCTAssertEqual(board.changeCount, change)
            XCTAssertFalse(paste.isCurrent)
            paste.restore()
            XCTAssertEqual(board.string(forType: type), "已改变")
        }
    }

    private final class ForbiddenProvider: NSObject, NSPasteboardItemDataProvider {
        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                        provideDataForType type: NSPasteboard.PasteboardType) {
            XCTFail("A protected or promised board must be rejected before reading any item")
        }
    }

    @MainActor
    func testScansAllDeclarationsBeforeReadingAnyContent() async throws {
        for marker in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                       "com.apple.pasteboard.promised-file-url", "com.apple.is-remote-clipboard"] {
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let first = NSPasteboardItem(), second = NSPasteboardItem()
            XCTAssertTrue(first.setDataProvider(ForbiddenProvider(), forTypes: [.string]))
            XCTAssertTrue(second.setData(Data(), forType: .init(marker)))
            board.clearContents()
            XCTAssertTrue(board.writeObjects([first, second]))
            let stamp = board.changeCount
            XCTAssertThrowsError(try TemporaryTextPaste(pasteboard: board, text: "结果"))
            XCTAssertEqual(board.changeCount, stamp)
        }
    }

    @MainActor
    func testRejectsExcessiveSnapshotsBeforeClearing() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = NSPasteboardItem()
        for i in 0..<33 { XCTAssertTrue(item.setData(Data([1]), forType: .init("local.test.item-\(i)"))) }
        board.clearContents()
        XCTAssertTrue(board.writeObjects([item]))
        let stamp = board.changeCount
        XCTAssertThrowsError(try TemporaryTextPaste(pasteboard: board, text: "结果"))
        XCTAssertEqual(board.changeCount, stamp)
    }
}
