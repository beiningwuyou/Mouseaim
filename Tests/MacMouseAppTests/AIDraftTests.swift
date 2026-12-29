import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

/// These tests use a private pasteboard and no CLI, accessibility reads or windows.
final class AIDraftTests: XCTestCase {
    @MainActor
    func testNewWritingStyleUpdatesSuspendedDraftWithoutReadingOrSendingIt() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let ai = AIWorkspace(directory: dir, live: false)
        defer {
            ai.shutdown()
            try? FileManager.default.removeItem(at: dir)
        }
        ai.openSettings = { _ in }
        let draft = AISession()
        draft.editInput("本地手动输入")
        draft.prepare(ai.organizer, in: ai, preserveInput: true)
        ai.visitSettings(.skills, preserving: draft)
        var prefs = OrganizerPreferences()
        prefs.style = .technical
        prefs.discipline = "分布式系统"
        XCTAssertTrue(ai.update { $0.organizerPreferences = prefs })
        ai.fastOrganizer = true
        let resumed = ai.sessionForPanel(skill: nil)
        XCTAssertTrue(resumed === draft)
        XCTAssertEqual(resumed.input, "本地手动输入")
        XCTAssertTrue(resumed.skill?.instruction.contains("分布式系统") == true)
        XCTAssertEqual(resumed.serviceID, "codex")
        XCTAssertFalse(resumed.running)
        XCTAssertFalse(resumed.canReplace)
        let saved = try Data(contentsOf: AISettingsStore(directory: dir).url)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains(resumed.input))
    }

    @MainActor
    func testPreparingEmptyOrganizerDoesNotConsumeDraftOrPasteboard() async {
        let ai = AIWorkspace(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                             live: false)
        ai.fastOrganizer = true
        ai.openSettings = { _ in }
        let draft = AISession()
        draft.editInput("保留草稿")
        ai.visitSettings(.skills, preserving: draft)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("不得作为选文", forType: .string)
        let stamp = board.changeCount
        let staged = AISession(bridge: AITextBridge(pasteboard: board))
        staged.stageOrganizer(ai.organizer, in: ai)
        XCTAssertTrue(staged.readingSelection)
        XCTAssertEqual(staged.serviceID, "codex")
        XCTAssertTrue(staged.input.isEmpty && staged.result.isEmpty)
        XCTAssertFalse(staged.canReplace)
        XCTAssertEqual(board.changeCount, stamp)
        XCTAssertTrue(ai.suspendedSession === draft)
        XCTAssertEqual(draft.input, "保留草稿")
        staged.cancel()
        XCTAssertFalse(staged.running)
        ai.shutdown()
    }

    @MainActor
    func testCancelledSelectionCaptureNeverStartsCompletion() async throws {
        let ai = AIWorkspace(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                             live: false)
        let session = AISession()
        session.stageOrganizer(ai.organizer, in: ai)
        session.readSelection(from: .current) { XCTFail("Cancelled read cannot submit a turn") }
        session.cancel()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertFalse(session.running)
        XCTAssertTrue(session.input.isEmpty && session.partialResult.isEmpty && session.result.isEmpty)
        XCTAssertFalse(session.canReplace)
    }

    @MainActor
    func testChangingInputSourceKeepsManualDraftAndNeverStartsService() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        XCTAssertTrue(board.setString("剪贴板文本", forType: .string))
        let ai = AIWorkspace(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                             live: false)
        let session = AISession(bridge: AITextBridge(pasteboard: board))
        session.editInput("保留手动输入")
        var skill = AISkill.defaults[1]
        skill.input = .clipboard
        skill.output = .copy
        session.prepare(skill, in: ai, preserveInput: true)
        XCTAssertEqual(session.input, "保留手动输入")
        XCTAssertEqual(session.skill, skill)
        XCTAssertTrue(session.hasDraft)
        XCTAssertFalse(session.running)
        XCTAssertEqual(board.string(forType: .string), "剪贴板文本")
        skill.input = .selection
        skill.output = .replace
        session.prepare(skill, in: ai, preserveInput: true)
        XCTAssertEqual(session.input, "保留手动输入")
        XCTAssertFalse(session.canReplace)
        XCTAssertFalse(session.running)
    }

    @MainActor
    func testSettingsRetainInputAndResultButNotSelectionAndCloseDiscards() async throws {
        let ai = AIWorkspace(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
                             live: false)
        var requested: SettingsSection?
        ai.openSettings = { requested = $0 }
        let original = AISession()
        original.editInput("当前输入")
        original.result = "已有结果"
        original.canReplace = true
        ai.visitSettings(.aiServices, preserving: original)
        XCTAssertEqual(requested, .aiServices)
        XCTAssertTrue(ai.suspendedSession === original)
        let restored = ai.sessionForPanel(skill: nil)
        XCTAssertTrue(restored === original)
        XCTAssertNil(ai.suspendedSession)
        XCTAssertEqual(restored.input, "当前输入")
        XCTAssertEqual(restored.result, "已有结果")
        XCTAssertFalse(restored.canReplace)
        XCTAssertFalse(restored.running)
        ai.visitSettings(.skills, preserving: restored)
        ai.dismiss()
        XCTAssertNil(ai.suspendedSession)
    }

    @MainActor
    func testClipboardFailureRetainsInputAndResultUntilSuccessfulImport() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        let session = AISession(bridge: AITextBridge(pasteboard: board))
        session.editInput("先前输入")
        session.result = "先前结果"
        session.readClipboard()
        XCTAssertNotNil(session.feedback)
        XCTAssertEqual(session.input, "先前输入")
        XCTAssertEqual(session.result, "先前结果")
        XCTAssertTrue(board.setString("新输入", forType: .string))
        session.readClipboard()
        XCTAssertNil(session.feedback)
        XCTAssertEqual(session.input, "新输入")
        XCTAssertEqual(session.result, "")
        XCTAssertFalse(session.canReplace)
        XCTAssertFalse(session.running)
    }
}
