import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

final class PhraseLibraryTests: XCTestCase {
    @MainActor
    private func withLibrary(_ test: (URL, NSPasteboard, PhraseLibrary) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("phrase-\(UUID())", isDirectory: true)
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: dir)
        }
        try test(dir, board, PhraseLibrary(directory: dir, pasteboard: board))
    }

    @MainActor
    func testPersistAndCopyLiteralPromptIndependentlyOfHistoryAndAI() async throws {
        try withLibrary { dir, board, library in
            board.clearContents()
            XCTAssertTrue(board.setString("原有剪贴板", forType: .string))
            let stamp = board.changeCount
            let original = "  /检查\r\n\t输出 {{input}}，保留 \u{65}\u{301} 和 $name\n\n"
            var draft = Phrase(title: "  A 站 · Review \n", text: original)
            XCTAssertTrue(library.save(draft), library.error ?? "")
            draft.title = "A 站 · Review"
            XCTAssertEqual(library.items, [draft])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["phrases.json"])
            let file = dir.appendingPathComponent("phrases.json")
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o600)
            let history = ClipboardHistory(pasteboard: board)
            history.clear()
            let reopened = PhraseLibrary(directory: dir, pasteboard: board)
            XCTAssertEqual(reopened.items, [draft])
            XCTAssertTrue(try XCTUnwrap(reopened.items.first).text.utf8.elementsEqual(original.utf8))
            XCTAssertEqual(stamp, board.changeCount)
            XCTAssertEqual(reopened.matching(" review\n"), [draft])
            XCTAssertEqual(reopened.matching("{{input}}"), [draft])
            XCTAssertTrue(reopened.matching("不存在").isEmpty)
            XCTAssertTrue(reopened.copy(draft))
            XCTAssertTrue(try XCTUnwrap(board.string(forType: .string)).utf8.elementsEqual(original.utf8))
            XCTAssertFalse(history.enabled)
            XCTAssertTrue(history.buffer.entries.isEmpty)
        }
    }

    @MainActor
    func testEditAndDeleteAreDurableAndDoNotAcceptStaleActions() async throws {
        try withLibrary { dir, board, library in
            let first = Phrase(title: "常用回复", text: "第一版")
            let next = Phrase(title: "日程", text: "第二条")
            XCTAssertTrue(library.save(first))
            XCTAssertTrue(library.save(next))
            var edited = first
            edited.text = "第二版"
            XCTAssertTrue(library.save(edited))
            XCTAssertEqual(library.items, [next, edited])
            XCTAssertFalse(library.remove(first))
            XCTAssertFalse(library.copy(first))
            XCTAssertTrue(library.remove(edited))
            let reopened = PhraseLibrary(directory: dir, pasteboard: board)
            XCTAssertEqual(reopened.items, [next])
            XCTAssertTrue(reopened.remove(next))
            XCTAssertEqual(PhraseLibrary(directory: dir, pasteboard: board).items, [])
        }
    }

    @MainActor
    func testLegacyLibraryKeepsLiteralContentAndIDWhenAddingMetadata() async throws {
        try withLibrary { dir, board, _ in
            let file = dir.appendingPathComponent("phrases.json")
            let original = Phrase(title: "旧条目", text: "  {{input}}\r\n原始正文  ")
            let data = try JSONSerialization.data(withJSONObject: [
                ["id": original.id.uuidString, "title": original.title, "text": original.text]
            ])
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: file)
            let library = PhraseLibrary(directory: dir, pasteboard: board)
            XCTAssertFalse(library.readOnly)
            XCTAssertEqual(library.matching("", category: ""), [original])
            XCTAssertEqual(try Data(contentsOf: file), data)
            var edited = original
            edited.category = "  会议准备 \n"
            edited.isPinned = true
            XCTAssertTrue(library.save(edited))
            edited.category = "会议准备"
            let reopened = PhraseLibrary(directory: dir, pasteboard: board)
            XCTAssertEqual(reopened.items, [edited])
            XCTAssertEqual(reopened.matching(" 会议 "), [edited])
            XCTAssertTrue(reopened.matching("", category: "").isEmpty)
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        }
    }

    @MainActor
    func testPinningAndDraggingPreserveIndependentOrderAndRejectStaleRows() async throws {
        try withLibrary { dir, board, library in
            let stamp = board.changeCount
            let a = Phrase(title: "甲", text: "A")
            let b = Phrase(title: "乙", text: "B", isPinned: true)
            let c = Phrase(title: "丙", text: "C")
            for item in [c, b, a] { XCTAssertTrue(library.save(item)) }
            XCTAssertEqual(library.visibleItems, [b, a, c])
            XCTAssertTrue(library.togglePin(c))
            XCTAssertFalse(library.togglePin(c))
            var pinned = c
            pinned.isPinned = true
            XCTAssertEqual(library.visibleItems, [b, pinned, a])
            XCTAssertEqual(library.selectedID, c.id)
            XCTAssertFalse(library.move(c, to: a, after: false))
            XCTAssertFalse(library.move(pinned, to: a, after: false))
            XCTAssertTrue(library.togglePin(pinned))
            XCTAssertEqual(library.visibleItems, [b, a, c])
            XCTAssertTrue(library.togglePin(c))
            XCTAssertTrue(library.move(pinned, to: b, after: false))
            let reopened = PhraseLibrary(directory: dir, pasteboard: board)
            XCTAssertEqual(reopened.visibleItems, [pinned, b, a])
            XCTAssertEqual(reopened.items, [a, pinned, b])
            XCTAssertEqual(board.changeCount, stamp)
        }
    }

    @MainActor
    func testFilteredMoveReordersOnlyVisibleSlotsWithinOnePinGroup() async throws {
        try withLibrary { dir, board, library in
            let a = Phrase(title: "甲", text: "tag A", category: "沟通")
            let other = Phrase(title: "例外", text: "tag D", category: "写作")
            let pin = Phrase(title: "最常用", text: "tag P", category: "沟通", isPinned: true)
            let b = Phrase(title: "乙", text: "tag B", category: "沟通")
            let hidden = Phrase(title: "隐藏", text: "E", category: "沟通")
            let c = Phrase(title: "丙", text: "tag C", category: "沟通")
            let original = [a, other, pin, b, hidden, c]
            for item in original.reversed() { XCTAssertTrue(library.save(item)) }
            library.selectedCategory = "沟通"
            XCTAssertEqual(library.matching("tag", category: "沟通"), [pin, a, b, c])
            XCTAssertFalse(library.move(other, to: c, after: true, category: "沟通", query: "tag"))
            XCTAssertFalse(library.move(a, to: hidden, after: true, category: "沟通", query: "tag"))
            XCTAssertFalse(library.move(a, to: b, after: false, category: "沟通", query: "tag"))
            XCTAssertTrue(library.move(a, to: c, after: true, category: "沟通", query: "tag"))
            XCTAssertEqual(library.matching("tag", category: "沟通"), [pin, b, c, a])
            XCTAssertEqual(library.selectedID, a.id)
            XCTAssertEqual(PhraseLibrary(directory: dir, pasteboard: board).items, [b, other, pin, c, hidden, a])
            XCTAssertTrue(library.move(a, to: b, after: false, category: "沟通", query: "tag"))
            XCTAssertEqual(library.items, original)
        }
    }

    @MainActor
    func testCategoryValidationRenameMergeAndRemovalPreserveFilterAndText() async throws {
        try withLibrary { dir, board, library in
            for invalid in ["全部", " 置顶 ", "未分类", "多\n行", "一\t二", String(repeating: "名", count: 17)] {
                XCTAssertNotNil(Phrase.categoryError(invalid))
                XCTAssertFalse(library.save(Phrase(title: "测试", text: "文本", category: invalid)))
            }
            XCTAssertNil(Phrase.categoryError(String(repeating: "名", count: 16)))
            let a = Phrase(title: "甲", text: "正文一", category: "分类2")
            let b = Phrase(title: "乙", text: "正文二", category: "分类10", isPinned: true)
            let c = Phrase(title: "丙", text: "正文三", category: "分类2")
            for item in [a, b, c] { XCTAssertTrue(library.save(item)) }
            XCTAssertEqual(library.categories, ["分类2", "分类10"])
            library.selectedCategory = a.category
            XCTAssertFalse(library.renameCategory(a.category, to: "全部"))
            XCTAssertTrue(library.renameCategory(a.category, to: " 新名称 "))
            XCTAssertEqual(library.selectedCategory, "新名称")
            XCTAssertEqual(library.visibleItems.map(\.id), [c.id, a.id])
            XCTAssertTrue(library.renameCategory("新名称", to: b.category))
            XCTAssertEqual(library.categories, [b.category])
            XCTAssertEqual(library.visibleItems.map(\.id), [b.id, c.id, a.id])
            XCTAssertTrue(library.renameCategory(b.category, to: ""))
            XCTAssertNil(library.selectedCategory)
            XCTAssertEqual(library.matching("正文"), library.visibleItems)
            let reopened = PhraseLibrary(directory: dir, pasteboard: board)
            XCTAssertTrue(reopened.categories.isEmpty)
            XCTAssertEqual(reopened.matching("", category: "").map(\.text), [b.text, c.text, a.text])
            XCTAssertTrue(reopened.save(a))
            reopened.selectedCategory = a.category
            XCTAssertTrue(reopened.remove(a))
            XCTAssertNil(reopened.selectedCategory)
        }
    }

    @MainActor
    func testPaletteSelectionUsesCategoryAndResetsAfterDismissal() async throws {
        try withLibrary { _, board, library in
            let one = Phrase(title: "第一个", text: "A", category: "甲"), two = Phrase(title: "第二个", text: "B")
            XCTAssertTrue(library.save(one))
            XCTAssertTrue(library.save(two))
            library.highlight(one)
            XCTAssertEqual(library.selectedID, one.id)
            XCTAssertEqual(library.matching("第二"), [two])
            XCTAssertEqual(library.selectedID, one.id, "管理页搜索不应干扰浮窗选择")
            library.selectedCategory = ""
            XCTAssertNil(library.selectedID)
            XCTAssertTrue(library.copy(try XCTUnwrap(library.visibleItems.first), paste: true))
            XCTAssertEqual(board.string(forType: .string), two.text)
            XCTAssertNil(library.selectedCategory)
            let stamp = board.changeCount
            library.selectedCategory = "无匹配"
            XCTAssertTrue(library.visibleItems.isEmpty)
            library.dismiss()
            XCTAssertEqual(board.changeCount, stamp)
            XCTAssertNil(library.selectedCategory)
            let pinned = Phrase(title: "第三个", text: "C", category: "工作", isPinned: true)
            let unpinned = Phrase(title: "第四个", text: "D", category: "工作")
            XCTAssertTrue(library.save(pinned))
            XCTAssertTrue(library.save(unpinned))
            library.selectedCategory = "工作"
            library.highlight(unpinned)
            XCTAssertEqual(library.selectedID, unpinned.id)
            library.selectedCategory = ""
            XCTAssertNil(library.selectedID)
            XCTAssertTrue(library.copy(try XCTUnwrap(library.visibleItems.first), paste: true))
            XCTAssertEqual(board.string(forType: .string), two.text)
            XCTAssertNil(library.selectedCategory)
            library.selectedCategory = "工作"
            XCTAssertTrue(library.copy(try XCTUnwrap(library.visibleItems.first), paste: true))
            XCTAssertEqual(board.string(forType: .string), pinned.text)
            XCTAssertNil(library.selectedCategory)
        }
    }

    @MainActor
    func testRejectInvalidContentAndDuplicateNames() async throws {
        try withLibrary { dir, board, library in
            let valid = Phrase(title: "API", text: String(repeating: "x", count: 65536))
            XCTAssertTrue(library.save(valid))
            for bad in [Phrase(title: " api ", text: "重复"), Phrase(title: " ", text: "内容"),
                        Phrase(title: "名称", text: "\n "), Phrase(title: "换\n行", text: "a"),
                        Phrase(title: "名称", text: "x\0"), Phrase(title: "名称", text: valid.text + "字")] {
                XCTAssertNotNil(library.validationError(for: bad))
                XCTAssertFalse(library.save(bad))
            }
            XCTAssertEqual(PhraseLibrary(directory: dir, pasteboard: board).items, [valid])
        }
    }

    @MainActor
    func testCorruptDuplicateOrExternallyEditedFileNeverGetsOverwritten() async throws {
        try withLibrary { dir, board, library in
            let phrase = Phrase(title: "回复", text: "原文", category: "沟通")
            let file = dir.appendingPathComponent("phrases.json")
            XCTAssertTrue(library.save(phrase))
            let invalid = Phrase(title: "回复", text: "原文", category: "全部")
            for data in [Data("{".utf8), try JSONEncoder().encode([phrase, phrase]), try JSONEncoder().encode([invalid])] {
                try data.write(to: file)
                let reopened = PhraseLibrary(directory: dir, pasteboard: board)
                XCTAssertTrue(reopened.readOnly)
                XCTAssertNotNil(reopened.error)
                XCTAssertFalse(reopened.save(phrase))
                XCTAssertEqual(try Data(contentsOf: file), data)
            }
            XCTAssertFalse(library.togglePin(phrase))
            XCTAssertFalse(library.renameCategory(phrase.category, to: "工作"))
            XCTAssertFalse(library.remove(phrase))
            XCTAssertTrue(library.readOnly)
            XCTAssertEqual(library.items, [phrase])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["phrases.json"])
        }
    }
}
