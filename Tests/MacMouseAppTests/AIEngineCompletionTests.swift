import Foundation
import MacMouseCore
import XCTest
@testable import MacMouseApp

/// Local pipe fixtures only. No real CLI, account, network or clipboard access.
@MainActor
final class AIEngineCompletionTests: XCTestCase {
    private func fixture(_ body: String, checkInput: Bool = false) throws -> AIPoint {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("codex")
        let script = "#!/bin/sh\nset -eu\n" + (checkInput ? "" : "cat >/dev/null\n") + body + "\n"
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return AIPoint(id: "codex", name: "Fixture", path: executable.path)
    }

    func testQuickSummarySendsFileBodyOnlyAndPreviewsWithoutWritingBack() async throws {
        let point = try fixture(#"""
        case "$*" in *"周四交付"*|*"README.md"*) exit 2;; esac
        request=$(cat)
        case "$request" in *"README.md"*|*"/var/"*) exit 3;; esac
        case "$request" in *"分点概括"*"# 交付计划"*"周四交付"*"验收时间待定"*) ;; *) exit 4;; esac
        echo '{"type":"turn.started"}'
        echo '{"type":"item.completed","item":{"type":"agent_message","text":"周四交付，验收时间待定。"}}'
        echo '{"type":"turn.completed"}'
        """#, checkInput: true)
        let root = URL(fileURLWithPath: point.path).deletingLastPathComponent()
        let file = root.appendingPathComponent("README.md")
        let body = "# 交付计划\n周四交付第一版。\n验收时间待定。"
        try body.write(to: file, atomically: true, encoding: .utf8)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let stamp = board.changeCount
        let ai = AIWorkspace(directory: root, live: false)
        defer { ai.shutdown() }
        let skill = try XCTUnwrap(ai.quickSkills.first { $0.name == "总结要点" })
        let session = AISession(bridge: AITextBridge(pasteboard: board))
        session.stageOrganizer(skill, in: ai)
        await withCheckedContinuation { done in
            session.readSelection(app: "com.apple.finder", read: {
                .file(try await AIFileInput.read([file]))
            }) {
                session.run(using: point)
                done.resume()
            }
        }
        for _ in 0..<150 where session.running { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(session.running)
        XCTAssertNil(session.review)
        XCTAssertNil(session.feedback)
        XCTAssertEqual(session.fileName, "README.md")
        XCTAssertEqual(session.input, body)
        XCTAssertEqual(session.result, "周四交付，验收时间待定。")
        XCTAssertFalse(session.canReplace)
        XCTAssertEqual(board.changeCount, stamp)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), body)
    }

    func testWritingPreferencesReachServiceOnStdinOnlyAfterRun() async throws {
        let point = try fixture(#"""
        test "$#" -gt 0
        case "$*" in *"仅用于模拟的选文"*|*"教育心理学"*) exit 2;; esac
        request=$(cat)
        case "$request" in
          *"学术写作"*"完整展开"*"教育心理学"*"保留量表名称"*"仅用于模拟的选文") ;;
          *) exit 3 ;;
        esac
        echo '{"type":"turn.started"}'
        echo '{"type":"item.completed","item":{"type":"agent_message","text":"样例检查通过"}}'
        echo '{"type":"turn.completed"}'
        """#, checkInput: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let ai = AIWorkspace(directory: root, live: false)
        defer { ai.shutdown(); try? FileManager.default.removeItem(at: root) }
        var draft = OrganizerPreferences()
        draft.style = .academic
        draft.detail = .detailed
        draft.discipline = "教育心理学"
        draft.requirements = "保留量表名称"
        XCTAssertTrue(ai.update { $0.organizerPreferences = draft })
        let session = AISession()
        session.editInput("仅用于模拟的选文")
        session.prepare(ai.organizer, in: ai, preserveInput: true)
        XCTAssertFalse(session.running)
        session.run(using: point)
        for _ in 0..<150 where session.running { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(session.running)
        XCTAssertEqual(session.result, "样例检查通过")
        XCTAssertEqual(session.input, "仅用于模拟的选文")
        XCTAssertFalse(session.canReplace)
    }

    func testReturnsOnceTurnSucceedsAndDrainsTheLiveChild() async throws {
        let point = try fixture(#"""
        pwd > "$0.cwd"
        echo '{"type":"item.completed","item":{"type":"error","severity":"warning","message":"private"}}'
        echo '{"type":"turn.started"}'
        printf '%s' '{"type":"item.completed","item":{"type":"agent_message","text":"整'
        sleep 0.06
        echo '理成功"}}'
        printf '%s' '{"type":"turn.com'
        sleep 0.06
        echo 'pleted"}'
        i=0
        while [ ! -e "$0.release" ] && [ "$i" -lt 40 ]; do
            sleep 0.05
            i=$((i+1))
        done
        test -e "$0.release"
        echo 'end of shutdown'
        touch "$0.finished"
        """#)
        let answer = try await AIEngine.generate("example", using: point)
        XCTAssertEqual(answer, "整理成功")
        let scratch = try String(contentsOfFile: point.path + ".cwd", encoding: .utf8)
            .trimmingCharacters(in: .newlines)
        XCTAssertTrue(FileManager.default.fileExists(atPath: scratch))
        try Data().write(to: URL(fileURLWithPath: point.path + ".release"))
        let deadline = ContinuousClock.now + .seconds(3)
        while FileManager.default.fileExists(atPath: scratch), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: point.path + ".finished"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch))
    }

    func testFailureInterruptionAndStaleOutputNeverSucceed() async throws {
        for ending in [
            #"echo '{"type":"turn.failed","error":{"message":"private"}}'"#,
            #"echo '{"type":"turn.interrupted"}'"#,
            #"echo '{"type":"item.completed","item":{"type":"error","severity":"error","message":"private"}}'"#,
            #"echo '{"type":"turn.completed","status":"failed"}'"#,
            #"echo '{"type":"turn.started"}'; echo '{"type":"turn.completed"}'"#,
            "exit 7"
        ] {
            let point = try fixture(#"""
            echo '{"type":"turn.started"}'
            echo '{"type":"item.completed","item":{"type":"agent_message","text":"private draft"}}'
            sleep 0.05
            \#(ending)
            """#)
            do {
                _ = try await AIEngine.generate("example", using: point)
                XCTFail("Unexpected response for \(ending)")
            } catch {
                XCTAssertFalse(error.localizedDescription.contains("private"))
            }
        }
    }

    func testLegacyExitWithoutTerminalEventAllowsOnlyCompletedMessages() async throws {
        let point = try fixture(#"""
        echo '{"type":"item.completed","item":{"type":"agent_message","text":"old"}}'
        printf '%s' '{"type":"item.completed","item":{"type":"agent_message","text":"final"}}'
        """#)
        let answer = try await AIEngine.generate("example", using: point)
        XCTAssertEqual(answer, "final")
    }

    func testCancellationBeforeTerminalEventRemovesScratchAndDiscardsDraft() async throws {
        let point = try fixture(#"""
        echo '{"type":"item.completed","item":{"type":"agent_message","text":"draft"}}'
        pwd > "$0.cwd"
        sleep 3
        echo '{"type":"turn.completed"}'
        """#)
        let task = Task { try await AIEngine.generate("example", using: point) }
        let deadline = ContinuousClock.now + .seconds(2)
        while !FileManager.default.fileExists(atPath: point.path + ".cwd"), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancelled turn must not supply text")
        } catch is CancellationError {}
        let scratch = try String(contentsOfFile: point.path + ".cwd", encoding: .utf8)
            .trimmingCharacters(in: .newlines)
        XCTAssertFalse(scratch.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: scratch))
    }
}
