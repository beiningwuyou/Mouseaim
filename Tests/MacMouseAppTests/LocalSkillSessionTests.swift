import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

final class LocalSkillSessionTests: XCTestCase {
    @MainActor private func waitForResult(_ session: AISession) async throws {
        for _ in 0..<200 where session.running { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(session.running)
        XCTAssertNil(session.review)
    }

    @MainActor
    func testManualLocalRecipeNeverNeedsServiceAndKeepsLiteralResult() async throws {
        let ai = AIWorkspace(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), live: false)
        defer { ai.shutdown() }
        var skill = AISkill(operations: [.uniqueLines, .checklist])
        skill.name = "今日任务"
        skill.input = .manual
        let session = AISession()
        session.prepare(skill, in: ai)
        session.editInput("**核对**\n更新文档\n更新文档")
        XCTAssertNil(session.serviceID)
        session.run(using: nil)
        try await waitForResult(session)
        XCTAssertEqual(session.result, "- [ ] **核对**\n- [ ] 更新文档")
        XCTAssertNil(session.feedback)
        var text = AIResultText()
        let storage = NSMutableAttributedString()
        _ = text.update(session.result, streaming: false, in: storage)
        XCTAssertTrue(text.update(session.result, streaming: false, markdown: false, in: storage))
        XCTAssertEqual(storage.string, session.result)
        session.editInput("另一个任务")
        XCTAssertTrue(session.result.isEmpty)
        session.run(using: AIPoint(id: "codex", name: "Test", path: "/missing"))
        try await waitForResult(session)
        XCTAssertEqual(session.result, "- [ ] 另一个任务")
    }

    @MainActor
    func testLocalClipboardAutoCopySkipsOverwrittenAndCancelledResults() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let ai = AIWorkspace(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), live: false)
        defer { ai.shutdown() }
        var skill = AISkill.localDefaults[0]
        skill.input = .clipboard
        skill.output = .copy
        let session = AISession(bridge: AITextBridge(pasteboard: board))
        XCTAssertTrue(board.setString(" One\n One\n\n Two  ", forType: .string))
        session.prepare(skill, in: ai)
        XCTAssertEqual(session.input, " One\n One\n\n Two  ")
        XCTAssertFalse(session.canReplace)
        session.run(using: nil)
        try await waitForResult(session)
        XCTAssertEqual(board.string(forType: .string), "One\nTwo")
        XCTAssertEqual(session.feedback, "已复制")
        session.run(using: nil)
        board.clearContents()
        XCTAssertTrue(board.setString("刚刚复制的内容", forType: .string))
        try await waitForResult(session)
        XCTAssertEqual(board.string(forType: .string), "刚刚复制的内容")
        XCTAssertTrue(session.feedback?.contains("跳过自动复制") == true)
        session.run(using: nil)
        session.cancel()
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertTrue(session.result.isEmpty)
        XCTAssertEqual(board.string(forType: .string), "刚刚复制的内容")
    }

    @MainActor
    func testLocalErrorsDoNotWriteOrSubmitAndEditsRetainDraft() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let ai = AIWorkspace(directory: root, live: false)
        defer { ai.shutdown(); try? FileManager.default.removeItem(at: root) }
        ai.openSettings = { _ in }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let stamp = board.changeCount
        var skill = AISkill(operations: [.formatJSON])
        skill.name = "解析数据"
        skill.input = .manual
        skill.output = .copy
        XCTAssertTrue(ai.update { $0.saveSkill(skill) })
        let session = AISession(bridge: AITextBridge(pasteboard: board))
        session.prepare(skill, in: ai)
        session.editInput("不完整的 JSON {")
        session.run(using: nil)
        try await waitForResult(session)
        XCTAssertEqual(board.changeCount, stamp)
        XCTAssertTrue(session.result.isEmpty)
        XCTAssertTrue(session.feedback?.contains("JSON") == true)
        ai.visitSettings(.skills, preserving: session)
        skill.operations = [.trimLines]
        skill.output = .preview
        XCTAssertTrue(ai.update { $0.saveSkill(skill) })
        let resumed = ai.sessionForPanel(skill: nil)
        XCTAssertTrue(resumed === session)
        XCTAssertEqual(resumed.input, "不完整的 JSON {")
        XCTAssertEqual(resumed.skill, skill)
        XCTAssertNil(resumed.serviceID)
        XCTAssertFalse(resumed.running)
        let saved = try Data(contentsOf: AISettingsStore(directory: root).url)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains(resumed.input))
    }

    @MainActor
    func testIndependentActionsReachTheQuickToolsAndMenu() async {
        let menu = QuickSkillMenu().makeMenu(settings: AISettings(), config: .default, localOnly: false)
        XCTAssertEqual(menu.items.first?.title, "AI 面板…")
        guard case .aiPanel = menu.items.first?.representedObject as? QuickSkillMenu.Choice else {
            return XCTFail("AI 面板应独立打开，不直接执行任何 Skill")
        }
        XCTAssertNil(menu.item(withTitle: "常用语…"))
        XCTAssertFalse(menu.items.contains { $0.title.contains("常用 Prompt") })
        for id in ["phrases", "localSkill", "quickSkills", "ai"] {
            var received: String?
            SystemActionExecutor.execute(actionID: id, config: .default) { received = $0 }
            XCTAssertEqual(id, received)
        }
    }
}
