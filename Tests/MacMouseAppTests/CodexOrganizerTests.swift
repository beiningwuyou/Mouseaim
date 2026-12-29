import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

/// Exercise the actual stdio transport with a disposable, offline JSON-RPC peer.
@MainActor
final class CodexOrganizerTests: XCTestCase {
    private func fixture(_ scenario: String) throws -> AIPoint {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("codex")
        let script = #"""
        #!/usr/bin/python3 -I
        import json, os, sys, time

        def record(event):
            with open(sys.argv[0] + '.events', 'a') as log:
                print(event, file=log)

        def send(**data):
            print(json.dumps(data), flush=True)

        if 'exec' in sys.argv:
            record('exec')
            assert sys.stdin.read() == 'sample'
            send(type='item.completed', item=dict(type='agent_message', text='fallback'))
            send(type='turn.completed')
            sys.exit(0)

        assert 'app-server' in sys.argv and '--stdio' in sys.argv
        thread, count = None, 0
        for line in sys.stdin:
            message = json.loads(line)
            method, p = message['method'], message.get('params', {})
            if method != 'turn/start':
                assert 'sample' not in line
            if method == 'initialized':
                continue
            response = {}
            if method == 'thread/unsubscribe':
                assert p['threadId'] == thread
                thread = None
            elif method == 'thread/start':
                assert thread is None and p['ephemeral'] and p['isolatedDynamicTools']
                count += 1
                thread, model = 't' + str(count), p['model']
                effort = p['config']['model_reasoning_effort']
                intent = 'rewrite' if 'Rewrite text only' in p['baseInstructions'] else 'text'
                if intent == 'text':
                    assert 'revised text' not in p['developerInstructions'] and 'Never call tools' in p['developerInstructions']
                if model == 'unsupported':
                    record('unsupported')
                response = dict(model=model, modelProvider='openai', approvalPolicy='never',
                                isolatedDynamicTools=model != 'unsupported', instructionSources=[],
                                sandbox=dict(type='readOnly', networkAccess=False),
                                thread=dict(id=thread, ephemeral=True))
            elif method == 'turn/start':
                assert p['effort'] == effort
                if model in ('mixed', 'gpt-6-luna'):
                    record('%s %s' % (intent, effort))
                if model.startswith('switch-'):
                    record('%s %s' % (model, effort))
                record('turn %d %s' % (os.getpid(), p['threadId']))
                assert thread == p['threadId'] and p['input'][0]['text'] == 'sample'
                if model == 'disconnect':
                    sys.exit(1)
                response = dict(turn=dict(id='a'))
            if method != 'turn/start' or model != 'early':
                send(id=message['id'], result=response)
            if method != 'turn/start':
                continue
            scope = dict(threadId=thread, turnId='a')
            item = dict(type='agentMessage', id='m', phase='final_answer')
            send(method='item/started', params=dict(scope, item=item))
            send(method='item/agentMessage/delta', params=dict(scope, itemId='m', delta=thread))
            if model == 'early':
                send(id=message['id'], result=response)
            if model == 'cancel':
                time.sleep(8)
            send(method='item/completed', params=dict(scope, item=dict(item, text=thread + ' final')))
            status = 'failed' if model == 'failure' else 'completed'
            send(method='turn/completed', params=dict(threadId=thread, turn=dict(id='a', status=status)))
        """#
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        return AIPoint(id: "codex", name: "Fixture", path: executable.path, model: scenario, effort: "low")
    }

    private func events(_ point: AIPoint) throws -> [String] {
        try String(contentsOfFile: point.path + ".events", encoding: .utf8)
            .split(separator: "\n").map(String.init)
    }

    func testReusesProcessButStartsFreshThreadsAndPreviewsBeforeCompletion() async throws {
        let organizer = CodexOrganizer()
        defer { organizer.stop() }
        let point = try fixture("ok")
        organizer.warm(point)
        var output: [String] = []
        for _ in 0..<2 {
            let answer = try await organizer.generate("sample", using: point) { output.append($0) }
            output.append(answer)
        }
        XCTAssertEqual(output, ["t1", "t1 final", "t2", "t2 final"])
        let calls = try events(point)
        let pid = try XCTUnwrap(calls.first?.split(separator: " ").dropFirst().first)
        XCTAssertEqual(calls, ["turn \(pid) t1", "turn \(pid) t2"])
    }

    func testSwitchingPurposeReplacesEmptyThreadAndUsesRequestedEffort() async throws {
        for level in ["none", "minimal", "low"] {
            var point = try fixture("mixed")
            point.effort = level
            let runner = CodexOrganizer()
            defer { runner.stop() }
            runner.warm(point, purpose: .text)
            for purpose in [CodexOrganizer.Purpose.text, .rewrite, .text] {
                var first = ""
                let answer = try await runner.generate("sample", using: point, purpose: purpose) { first = $0 }
                XCTAssertEqual(answer, first + " final")
            }
            let log = try events(point)
            XCTAssertEqual(log.filter { !$0.hasPrefix("turn ") }, ["text " + level, "rewrite " + level, "text " + level])
            let calls = log.filter { $0.hasPrefix("turn ") }.map { $0.split(separator: " ") }
            XCTAssertEqual(Set(calls.map { $0[1] }).count, 1)
            XCTAssertEqual(Set(calls.map { $0[2] }).count, 3)
        }
    }

    func testModelAndEffortSwitchesUseFreshThreadsOnOneProcess() async throws {
        let runner = CodexOrganizer()
        defer { runner.stop() }
        var point = try fixture("switch-light")
        runner.warm(point, purpose: .text)
        let cases = [("switch-light", "low"), ("switch-capable", "low"),
                     ("switch-capable", "minimal"), ("switch-light", "low")]
        for (model, effort) in cases {
            point.model = model
            point.effort = effort
            var first = ""
            let answer = try await runner.generate("sample", using: point, purpose: .text) { first = $0 }
            XCTAssertEqual(answer, first + " final")
        }
        let log = try events(point)
        XCTAssertEqual(log.filter { !$0.hasPrefix("turn ") }, cases.map { $0.0 + " " + $0.1 })
        let calls = log.filter { $0.hasPrefix("turn ") }.map { $0.split(separator: " ") }
        XCTAssertEqual(Set(calls.map { $0[1] }).count, 1)
        XCTAssertEqual(Set(calls.map { $0[2] }).count, cases.count)
    }

    func testSpeedModeStreamsPlainPanelAndSkillsWithoutChangingOriginalPreferences() async throws {
        var point = try fixture("gpt-6-luna")
        let dir = URL(fileURLWithPath: point.path).deletingLastPathComponent()
        let catalog = AIModelCatalog(choices: ["codex": [.init(id: point.model, efforts: ["low"])]])
        let ai = AIWorkspace(directory: dir, live: false, catalog: catalog)
        defer { ai.shutdown() }
        XCTAssertTrue(ai.update {
            $0.models["codex"] = "manual"
            $0.setEffort("high", for: "codex")
            $0.codexSpeedPreferred = true
        })
        let saved = AIWorkspace(directory: dir, live: false, catalog: catalog)
        XCTAssertEqual(saved.settings.codexSpeedPreferred, true)
        point = catalog.configured(point, settings: saved.settings)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("unchanged", forType: .string)
        var skill = AISkill.defaults[1]
        skill.instruction = "{{input}}"
        for task in [nil, Optional(skill)] {
            let session = AISession(bridge: AITextBridge(pasteboard: board))
            session.editInput("sample")
            session.prepare(task, in: ai, preserveInput: true)
            session.run(using: point)
            let deadline = ContinuousClock.now + .seconds(3)
            while session.running && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(session.result.hasSuffix(" final"), session.feedback ?? "missing response")
            XCTAssertEqual(board.string(forType: .string), "unchanged")
        }
        XCTAssertEqual(try events(point).filter { $0 == "text low" }.count, 2)
        XCTAssertTrue(ai.update { $0.codexSpeedPreferred = nil })
        let restored = catalog.configured(point, settings: ai.settings)
        XCTAssertEqual(restored.model, "manual")
        XCTAssertEqual(restored.effort, "high")
    }

    func testNeverResubmitsAfterSendingSelectionEvenIfNoReplyArrives() async throws {
        for scenario in ["failure", "disconnect"] {
            let organizer = CodexOrganizer()
            defer { organizer.stop() }
            let point = try fixture(scenario)
            do {
                _ = try await organizer.generate("sample", using: point) { _ in }
                XCTFail("Unexpected successful turn for \(scenario)")
            } catch {
                XCTAssertFalse(error.localizedDescription.contains("sample"))
            }
            let calls = try events(point)
            XCTAssertEqual(calls.count, 1)
            XCTAssertTrue(calls.first?.hasPrefix("turn ") == true)
        }
    }

    func testUnavailableIsolationFallsBackBeforeSubmittingAnySelection() async throws {
        let organizer = CodexOrganizer()
        defer { organizer.stop() }
        let point = try fixture("unsupported")
        let answer = try await organizer.generate("sample", using: point) { _ in XCTFail("Unexpected preview") }
        XCTAssertEqual(answer, "fallback")
        XCTAssertEqual(try events(point), ["unsupported", "exec"])
    }

    func testFirstDeltaCanArriveBeforeTheStartResponse() async throws {
        let service = CodexOrganizer()
        defer { service.stop() }
        var parts: [String] = []
        let answer = try await service.generate("sample", using: fixture("early")) { parts.append($0) }
        XCTAssertEqual(parts, ["t1"])
        XCTAssertEqual(answer, "t1 final")
    }

    func testStopDiscardsStreamWithoutResendingOrCopying() async throws {
        let point = try fixture("cancel")
        let ai = AIWorkspace(directory: URL(fileURLWithPath: point.path).deletingLastPathComponent(), live: false)
        defer { ai.shutdown() }
        ai.fastOrganizer = true
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let session = AISession(bridge: AITextBridge(pasteboard: board))
        session.editInput("sample")
        var skill = ai.organizer
        skill.instruction = "{{input}}"
        session.prepare(skill, in: ai, preserveInput: true)
        session.run(using: point)
        let until = ContinuousClock.now + .seconds(3)
        while session.running && session.partialResult.isEmpty && ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(session.partialResult, "t1")
        session.copy()
        session.cancel()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertFalse(session.running)
        XCTAssertTrue(session.result.isEmpty && session.partialResult.isEmpty)
        XCTAssertEqual(session.input, "sample")
        XCTAssertEqual(board.string(forType: .string), "original")
        XCTAssertEqual(try events(point).count, 1)
    }

    func testExistingAutomaticCopyUsesOnlyFinalText() async throws {
        let point = try fixture("copy")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let session = AISession(bridge: AITextBridge(pasteboard: board))
        var skill = AISkill.organizeSelection
        skill.output = .copy
        skill.instruction = "{{input}}"
        session.skill = skill
        session.editInput("sample")
        session.run(using: point)
        let until = ContinuousClock.now + .seconds(3)
        while session.running && ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(session.result, "fallback")
        XCTAssertEqual(board.string(forType: .string), "fallback")
    }

    func testStreamIgnoresDifferentTurnsAndCommentaryAndUsesAuthoritativeFinal() throws {
        var stream = OrganizerTurn(thread: "active", turn: "new")
        func event(_ method: String, _ fields: [String: Any], turn: String = "new") -> [String: Any] {
            var params = fields
            params["threadId"] = "active"
            params["turnId"] = turn
            return ["method": method, "params": params]
        }
        let start = ["type": "agentMessage", "id": "m", "phase": "final_answer"]
        var note = start
        note["phase"] = "commentary"
        let part = event("item/agentMessage/delta", ["itemId": "m", "delta": "预览"])
        XCTAssertNil(try stream.consume(event("item/started", ["item": note])))
        XCTAssertNil(try stream.consume(part))
        XCTAssertNil(try stream.consume(event("item/started", ["item": start])))
        XCTAssertNil(try stream.consume(event("item/agentMessage/delta", ["itemId": "m", "delta": "旧"], turn: "old")))
        XCTAssertNil(try stream.consume(event("item/agentMessage/delta", ["itemId": "other", "delta": "旧"])))
        XCTAssertEqual(try stream.consume(part), .preview("预览"))
        var done = start
        done["text"] = "**终稿**"
        XCTAssertNil(try stream.consume(event("item/completed", ["item": done])))
        XCTAssertNil(try stream.consume(event("turn/completed", ["turn": ["id": "old", "status": "completed"]])))
        XCTAssertEqual(try stream.consume(event("turn/completed", ["turn": ["id": "new", "status": "completed"]])), .complete("**终稿**"))
    }
}
