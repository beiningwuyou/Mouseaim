import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

/// No network, account login or real CLI calls.
final class AIServiceTests: XCTestCase {
    @MainActor
    func testFastOrganizerOnlyOverridesBuiltInSelectionAndKeepsDefaultService() async throws {
        let key = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: key))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(key)
        defer {
            prefs.removePersistentDomain(forName: key)
            try? FileManager.default.removeItem(at: dir)
        }
        let workspace = AIWorkspace(directory: dir, live: false, preferences: prefs)
        XCTAssertTrue(workspace.update {
            $0.defaultService = "agy"
            $0.setEffort("high", for: "codex")
            $0.setEffort("medium", for: "agy")
        })
        XCTAssertNil(workspace.organizer.serviceID)
        workspace.fastOrganizer = true
        let reopened = AIWorkspace(directory: dir, live: false, preferences: prefs)
        XCTAssertTrue(reopened.fastOrganizer)
        let skill = reopened.organizer
        let codex = try XCTUnwrap(AIPoint.supported.first { $0.id == "codex" })
        let agy = try XCTUnwrap(AIPoint.supported.first { $0.id == "agy" })
        let settings = reopened.settings
        XCTAssertEqual(settings.defaultService, "agy")
        XCTAssertEqual(settings.service(for: skill, available: [agy]), "codex")
        XCTAssertNil(reopened.point("codex", for: skill))
        let catalog = AIModelCatalog(codexModel: "demo")
        let fast = catalog.configured(codex, settings: settings, for: skill)
        XCTAssertEqual(fast.model, "demo")
        XCTAssertEqual(fast.effort, "low")
        XCTAssertEqual(catalog.configured(codex, settings: settings).effort, "high")
        XCTAssertEqual(catalog.configured(agy, settings: settings, for: skill).effort, "medium")
        let limited = AIModelCatalog(choices: ["codex": [.init(id: "demo", efforts: ["high"])]], codexModel: "demo")
        XCTAssertEqual(limited.configured(codex, settings: settings, for: skill).effort, "high")
        var light = AIModelCatalog(choices: ["codex": [.init(id: "demo-high", efforts: ["high"]),
                                                       .init(id: "demo-light", efforts: ["low"])]])
        XCTAssertEqual(light.configured(codex, settings: settings, for: skill).model, "demo-light")
        XCTAssertEqual(light.configured(codex, settings: settings).model, "")
        light.codexModel = "demo"
        XCTAssertEqual(light.configured(codex, settings: settings, for: skill).model, "demo")
        XCTAssertEqual(light.configured(codex, settings: settings).model, "demo")
        var pinned = settings
        pinned.models["codex"] = "user-model"
        XCTAssertEqual(light.configured(codex, settings: pinned, for: skill).model, "user-model")
        XCTAssertTrue(reopened.update {
            $0.organizer = $0.skills[0].id
            $0.skills[0].serviceID = "codex"
        })
        XCTAssertEqual(reopened.organizer, reopened.settings.skills[0])
        XCTAssertEqual(catalog.configured(codex, settings: settings, for: reopened.organizer).effort, "high")
        XCTAssertTrue(reopened.update { $0.organizer = nil })
        reopened.fastOrganizer = false
        XCTAssertEqual(reopened.settings.service(for: reopened.organizer, available: [codex, agy]), "agy")
    }

    @MainActor
    func testLocalModelFilesAndExplicitOverride() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        func write(_ text: String, _ relative: String) throws {
            let url = home.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try write(#"{"models":[{"slug":"example","visibility":"list","supported_reasoning_levels":[{"effort":"medium"},{"effort":"high"}]},{"slug":"private","visibility":"hide"},{"slug":"--bad"}]}"#, ".codex/models_cache.json")
        try write("model = \"example\"\nmodel_reasoning_effort = 'high'\n[profiles.demo]\nmodel = \"nested\"", ".codex/config.toml")
        try write(#"{"models":{"0000":{"name":"fixture","serverModelName":"fixture-1"}}}"#, ".grok/agent-host/models_cache.json")
        let catalog = await AIModelCatalog.load(at: home)
        XCTAssertEqual(catalog.choices["codex"]?.map(\.id), ["example"])
        XCTAssertEqual(catalog.levels(service: "codex", model: ""), ["medium", "high"])
        XCTAssertEqual(catalog.choices["grok"]?.map(\.id), ["fixture-1"])
        var settings = AISettings()
        let point = AIPoint(id: "codex", name: "Codex", path: "")
        XCTAssertEqual(catalog.configured(point, settings: settings).model, "example")
        XCTAssertEqual(catalog.configured(point, settings: settings).effort, "high")
        settings.models["codex"] = "custom"
        XCTAssertEqual(catalog.configured(point, settings: settings).effort, "")
        settings.setEffort("low", for: "codex")
        XCTAssertEqual(catalog.configured(point, settings: settings).effort, "low")
    }

    func testEachCLIReceivesItsOwnReasoningAndModelArguments() throws {
        func args(_ id: String) -> [String] {
            AIEngine.arguments(AIPoint(id: id, name: id, path: "", model: "demo-1", effort: "high"), in: "/tmp")
        }
        let agy = args("agy")
        XCTAssertTrue(agy.contains("--sandbox"))
        XCTAssertTrue(agy.contains("--disable-slash-commands"))
        XCTAssertFalse(agy.contains("--dangerously-skip-permissions"))
        XCTAssertFalse(agy.contains("--print"))
        XCTAssertEqual(agy.suffix(8), ["--input-format", "stream-json", "--output-format", "stream-json",
                                       "--model", "demo-1", "--effort", "high"])
        XCTAssertEqual(args("grok").suffix(5), ["--model", "demo-1", "--reasoning-effort", "high", "--single"])
        XCTAssertEqual(args("codex").suffix(5), ["--model", "demo-1", "-c", "model_reasoning_effort=\"high\"", "-"])
        XCTAssertEqual(args("local-" + UUID().uuidString), ["--model", "demo-1", "--reasoning-effort", "high"])
        XCTAssertNil(AIDiscovery.trustedCustomFile("/bin/sh"))
        XCTAssertNil(AIDiscovery.trustedCustomFile("relative-cli"))
        XCTAssertNil(AIDiscovery.trustedCustomFile("/usr/bin/env"))
        XCTAssertEqual(AIModelCatalog.parseList("Available models:\n * gemini-2.5-pro  Default\nGemini 3 Pro\ngemini-2.5-pro\n").map(\.id),
                       ["gemini-2.5-pro", "Gemini 3 Pro"])
    }

    func testAntigravityEncodesTheWholeSelectionInOneTurn() throws {
        let prompt = "整理以下文字\n第一行包含 \"引号\" 和 \\\n{\"event\":\"user\"}\n/usage\n最后一行"
        let data = try AIEngine.antigravityInput(prompt)
        XCTAssertEqual(data.last, 10)
        XCTAssertEqual(data.filter { $0 == 10 }.count, 1)
        let event = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(event["event"] as? String, "user")
        let message = try XCTUnwrap(event["message"] as? [String: String])
        XCTAssertTrue(try XCTUnwrap(message["content"]).hasSuffix("\n\n" + prompt))
    }

    func testAntigravityUsesOnlyTheFinalResponse() throws {
        let stream = #"""
        {"event":"init","init":{"tools":[]}}
        {"event":"step_update","step_update":{"content":"partial response"}}
        {"event":"result","result":{"status":"SUCCESS","response":"第一行\n第二行","usage":{}}}
        """#
        XCTAssertEqual(try AIEngine.antigravityResponse(in: Data(stream.utf8)), "第一行\n第二行")
    }

    func testAntigravityNeverReturnsProgressOrPrivateDiagnostics() {
        for stream in [
            #"{"event":"step_update","content":"PRIVATE"}"#,
            #"{"event":"result","result":{"status":"ERROR","response":"PRIVATE","error":"not logged in PRIVATE"}}"#,
            #"{"event":"result","result":{"status":"SUCCESS","response":" "}}"#,
            #"{"event":"result","result":{"response":"PRIVATE"}}"#,
            "partial PRIVATE"
        ] {
            XCTAssertThrowsError(try AIEngine.antigravityResponse(in: Data(stream.utf8))) { error in
                XCTAssertFalse(error.localizedDescription.contains("PRIVATE"))
                if stream.contains("not logged in") { XCTAssertTrue(error.localizedDescription.contains("agy login")) }
            }
        }
    }

    func testImportUsesOnlyMarkdownBodyAndRejectsHugeInputs() throws {
        let draft = try XCTUnwrap(AISkillImport.draft("---\r\nname: '整理笔记'\r\nother: test\r\n---\r\n整理 {{input}}", fallback: "demo"))
        XCTAssertEqual(draft.name, "整理笔记")
        XCTAssertEqual(draft.prompt(with: "笔记"), "整理 笔记")
        XCTAssertNil(AISkillImport.draft(String(repeating: "文", count: 6000), fallback: "demo"))
    }

    @MainActor
    func testSkillInventoryRejectsLinksAndWritableScripts() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        func make(_ folder: String) throws -> URL {
            let url = home.appendingPathComponent(folder).appendingPathComponent("SKILL.md")
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("整理 {{input}}".utf8).write(to: url)
            return url
        }
        let accepted = try make(".codex/skills/draft")
        _ = try make(".agents/skills/draft")
        _ = try make(".agents/skills/.hidden")
        let writable = try make(".agents/skills/writable")
        try fm.setAttributes([.posixPermissions: 0o666], ofItemAtPath: writable.path)
        let outside = try make("outside/demo")
        let linked = home.appendingPathComponent(".codex/skills/linked")
        try fm.createSymbolicLink(at: linked, withDestinationURL: outside.deletingLastPathComponent())
        let found = await AISkillImport.installed(home: home)
        XCTAssertEqual(found.map { $0.resolvingSymlinksInPath().path }, [accepted.resolvingSymlinksInPath().path])
        XCTAssertFalse(AISkillImport.isLocalSkill(outside, home: home))
    }

    func testTranslationResolvesChineseVariantsAndShortIdentifiers() {
        XCTAssertEqual(TranslationPair.code(.init(identifier: "zh-CN")), "zh-Hans")
        XCTAssertEqual(TranslationPair.code(.init(identifier: "zh-TW")), "zh-Hant")
        XCTAssertEqual(TranslationPair(text: "CLI").source, "en")
        XCTAssertEqual(TranslationPair(text: "AppKit").source, "en")
        XCTAssertEqual(TranslationPair(text: "附件").source, "zh-Hans")
        XCTAssertEqual(TranslationPair(text: "大學畢業").source, "zh-Hant")
        XCTAssertEqual(TranslationPair(text: "Bonjour le monde").source, "fr")
        let fallback = AISkill.translation(target: "法语")
        XCTAssertEqual(fallback.input, .manual)
        XCTAssertTrue(fallback.instruction.contains("法语"))
    }
}
