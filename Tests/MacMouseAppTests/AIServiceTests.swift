import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

/// No network, account login or real CLI calls.
final class AIServiceTests: XCTestCase {
    func testSpeedModeUsesSavedSkillPreferenceNotNameOrService() throws {
        let codex = try XCTUnwrap(AIPoint.supported.first { $0.id == "codex" })
        let other = try XCTUnwrap(AIPoint.supported.first { $0.id == "agy" })
        var catalog = AIModelCatalog(choices: ["codex": [
            .init(id: "gpt-6-luna", efforts: ["low"]),
            .init(id: "gpt-6.3-astra", efforts: ["ultra", "low"]),
            .init(id: "gpt-6.2-astra", efforts: ["minimal", "low"])
        ]])
        var settings = AISettings()
        settings.codexSpeedPreferred = true
        settings.models = ["codex": "manual", "agy": "other"]
        settings.setEffort("high", for: "codex")
        let templates = AISkill.promptTemplates
        XCTAssertEqual(templates.filter { $0.prefersCapableCodex == true }.map(\.name), ["整理报错", "需求转开发任务"])
        for item in templates {
            let selected = catalog.configured(codex, settings: settings, for: item)
            XCTAssertEqual(selected.model, item.prefersCapableCodex == true ? "gpt-6.3-astra" : "gpt-6-luna")
            XCTAssertEqual(selected.effort, "low")
        }
        var skill = try XCTUnwrap(templates.first { $0.name == "整理报错" })
        skill.name = "故障摘要"
        settings.saveSkill(skill)
        let decoded = try JSONDecoder().decode(AISettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.skills.last, skill)
        XCTAssertEqual(catalog.configured(other, settings: settings, for: skill).model, "other")
        XCTAssertEqual(catalog.configured(codex, settings: settings, for: skill).model, "gpt-6.3-astra")
        var custom = AISkill.defaults[0]
        custom.name = "整理报错"
        XCTAssertEqual(catalog.configured(codex, settings: settings, for: custom).model, "gpt-6-luna")
        catalog.choices["codex"]?[1].efforts = ["high"]
        XCTAssertEqual(catalog.configured(codex, settings: settings, for: skill).effort, "minimal")
        catalog.choices["codex"]?.removeLast()
        XCTAssertEqual(catalog.configured(codex, settings: settings, for: skill).model, "gpt-6-luna")
        settings.codexSpeedPreferred = nil
        let manual = catalog.configured(codex, settings: settings, for: skill)
        XCTAssertEqual(manual.model, "manual")
        XCTAssertEqual(manual.effort, "high")
    }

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
        let light = AIModelCatalog(choices: ["codex": [.init(id: "gpt-6-luna", efforts: ["low"])]], codexModel: "demo")
        XCTAssertEqual(light.configured(codex, settings: settings, for: skill).model, "gpt-6-luna")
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

    func testCodexSpeedPreferenceAppliesToPanelQuickSkillAndOrganizerAndRestoresManualChoices() throws {
        let codex = AIPoint(id: "codex", name: "Codex", path: "/fixture/codex")
        let other = AIPoint(id: "agy", name: "Antigravity", path: "/fixture/agy")
        let catalog = AIModelCatalog(choices: ["codex": [
            .init(id: "gpt-6-luna", efforts: ["medium", "low", "none", "minimal"]),
            .init(id: "pinned", efforts: ["high", "low", "minimal"])
        ]])
        var settings = AISettings()
        settings.models = ["codex": "pinned", "agy": "other"]
        settings.setEffort("high", for: "codex")
        settings.setEffort("medium", for: "agy")
        var organizer = AISkill.organizeSelection
        organizer.serviceID = "codex"
        let quick = try XCTUnwrap(settings.skills.first)
        let original = catalog.configured(codex, settings: settings)
        XCTAssertEqual(original.model, "pinned")
        XCTAssertEqual(original.effort, "high")
        let originalOther = catalog.configured(other, settings: settings)
        settings.codexSpeedPreferred = true
        let tasks: [AISkill?] = [nil, quick, organizer]
        for skill in tasks {
            let fast = catalog.configured(codex, settings: settings, for: skill)
            XCTAssertEqual(fast.model, "gpt-6-luna")
            XCTAssertEqual(fast.effort, "none")
            XCTAssertEqual(fast.path, codex.path)
            XCTAssertEqual(catalog.configured(other, settings: settings, for: skill), originalOther)
        }
        settings.codexSpeedPreferred = false
        XCTAssertEqual(catalog.configured(codex, settings: settings), original)
        XCTAssertEqual(catalog.configured(codex, settings: settings, for: quick), original)
        let legacy = catalog.configured(codex, settings: settings, for: organizer)
        XCTAssertEqual(legacy.model, "pinned")
        XCTAssertEqual(legacy.effort, "minimal")
        settings.models["codex"] = nil
        XCTAssertEqual(catalog.configured(codex, settings: settings, for: organizer).effort, "none")
    }

    func testFastCodexRanksListedModelsAndUsesOnlyAdvertisedLowEfforts() {
        var catalog = AIModelCatalog(codexModel: "gpt-6-luna", codexEffort: "high")
        var settings = AISettings()
        settings.codexSpeedPreferred = true
        let point = AIPoint(id: "codex", name: "Codex", path: "")
        XCTAssertNil(catalog.fastCodex)
        XCTAssertEqual(catalog.configured(point, settings: settings).effort, "high")
        catalog.choices["codex"] = [
            .init(id: "other", efforts: ["none"]),
            .init(id: "gpt-6-luna", efforts: ["high", "medium"]),
            .init(id: "gpt-6.1-terra")
        ]
        XCTAssertNil(catalog.fastCodex)
        XCTAssertEqual(catalog.configured(point, settings: settings).effort, "high")
        catalog.choices["codex"] = [
            .init(id: "gpt-5.6-luna", efforts: ["none"]),
            .init(id: "gpt-6.2-sol", efforts: ["high", "low"]),
            .init(id: "gpt-6.1-terra", efforts: ["low", "minimal"]),
            .init(id: "gpt-6-luna", efforts: ["low", "minimal", "none"])
        ]
        for (id, effort) in [("gpt-6-luna", "none"), ("gpt-6.1-terra", "minimal"),
                             ("gpt-6.2-sol", "low"), ("gpt-5.6-luna", "none")] {
            XCTAssertEqual(catalog.fastCodex?.model, id)
            XCTAssertEqual(catalog.fastCodex?.effort, effort)
            catalog.choices["codex"]?.removeLast()
        }
        XCTAssertNil(catalog.fastCodex)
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
        try write(#"""
        {"models":[
            {"slug":"example","visibility":"list","supported_reasoning_levels":[{"effort":"medium"},{"effort":"high"}]},
            {"slug":"gpt-6-luna","visibility":"hide","supported_reasoning_levels":[{"effort":"none"}]},
            {"slug":"--bad"}
        ]}
        """#, ".codex/models_cache.json")
        try write("model = \"example\"\nmodel_reasoning_effort = 'high'\n[profiles.demo]\nmodel = \"nested\"", ".codex/config.toml")
        try write(#"{"models":{"0000":{"name":"fixture","serverModelName":"fixture-1"}}}"#, ".grok/agent-host/models_cache.json")
        let catalog = await AIModelCatalog.load(at: home)
        XCTAssertEqual(catalog.choices["codex"]?.map(\.id), ["example"])
        XCTAssertNil(catalog.fastCodex)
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

    func testManualSkillImportValidatesSelectedFileAndSizeLimits() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("整理笔记")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Skill.MD")
        try Data("整理 {{input}}".utf8).write(to: file)
        let draft = try XCTUnwrap(AISkillImport.draft(from: file))
        XCTAssertEqual(draft.name, "整理笔记")
        XCTAssertEqual(draft.prompt(with: "原文"), "整理 原文")

        let other = folder.appendingPathComponent("README.md")
        try fm.copyItem(at: file, to: other)
        XCTAssertNil(AISkillImport.draft(from: other))
        let link = root.appendingPathComponent("SKILL.md")
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertNil(AISkillImport.draft(from: link))
        let directory = root.appendingPathComponent("subfolder/SKILL.md")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        XCTAssertNil(AISkillImport.draft(from: directory))

        try Data([0xFF, 0xFE, 0x61]).write(to: file)
        XCTAssertNil(AISkillImport.draft(from: file))
        try Data(repeating: 0x61, count: 16_385).write(to: file)
        XCTAssertNil(AISkillImport.draft(from: file))

        // Keep the body valid so only the file size distinguishes these cases.
        let prefix = "---\ndescription: "
        let suffix = "\n---\n整理 {{input}}"
        let padding = String(repeating: "a", count: 65_536 - prefix.utf8.count - suffix.utf8.count)
        try Data((prefix + padding + suffix).utf8).write(to: file)
        XCTAssertEqual(AISkillImport.draft(from: file)?.instruction, "整理 {{input}}")
        try Data((prefix + padding + "a" + suffix).utf8).write(to: file)
        XCTAssertNil(AISkillImport.draft(from: file))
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
