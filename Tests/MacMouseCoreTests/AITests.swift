import XCTest
@testable import MacMouseCore

final class AITests: XCTestCase {
    func testPromptIsLiteralAndOnlyExpandedOnce() {
        var skill = AISkill.defaults[0]
        skill.instruction = "处理 {{input}}"
        let text = "中文 $1 \" $(echo 7) {{input}}\n第二行"
        XCTAssertEqual(skill.prompt(with: text), "处理 " + text)
        skill.instruction = "译成中文"
        XCTAssertEqual(skill.prompt(with: text), "译成中文\n\n" + text)
        XCTAssertNil(skill.prompt(with: "   "))
        XCTAssertNil(skill.prompt(with: String(repeating: "好", count: 22000)))
        skill.instruction = String(repeating: AISkill.placeholder, count: 1600)
        XCTAssertNil(skill.prompt(with: String(repeating: "X", count: 65536)))
    }

    func testModelIDsAndValidation() throws {
        XCTAssertTrue(AIPoint.validModel(""))
        XCTAssertTrue(AIPoint.validModel("name/test-2.5:mini"))
        XCTAssertFalse(AIPoint.validModel("--other"))
        XCTAssertFalse(AIPoint.validModel("one\ntwo"))
        var value = AISettings()
        value.skills.append(value.skills[0])
        XCTAssertThrowsError(try value.validate())
        value.skills = [AISkill()]
        XCTAssertThrowsError(try value.validate())
        value.skills = []
        XCTAssertNoThrow(try value.validate())
    }

    func testMissingCLIWillNotRouteToAnotherAccount() {
        var config = AISettings()
        let grokOnly = Array(AIPoint.supported.suffix(1))
        config.defaultService = "codex"
        var skill = AISkill.defaults[0]
        XCTAssertEqual(config.service(for: skill, available: grokOnly), "codex")
        skill.serviceID = "grok"
        XCTAssertEqual(config.service(for: skill, available: AIPoint.supported), "grok")
        config.disabled.insert("grok")
        config.defaultService = nil
        XCTAssertNil(config.service(for: nil, available: grokOnly))
    }

    func testConfigurationIsSeparateAndRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AISettingsStore(directory: dir)
        var config = try store.load()
        XCTAssertEqual(config.skills.count, 4)
        let mouse = ConfigStore(baseDirectory: dir)
        try mouse.save(.default)
        let original = try Data(contentsOf: mouse.configFileURL)
        config.defaultService = "codex"
        config.skills[0].input = .clipboard
        config.skills[0].output = .copy
        config.skills[0].serviceID = "grok"
        config.favorite = config.skills[0].id
        config.skills.reverse()
        config.models["codex"] = "test-model"
        try store.save(config)
        let loaded = try store.load()
        XCTAssertEqual(loaded, config)
        XCTAssertEqual(loaded.preferredSkill?.output, .copy)
        XCTAssertEqual(try Data(contentsOf: mouse.configFileURL), original)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int, 0o600)
        config.models["codex"] = "--help"
        XCTAssertThrowsError(try store.save(config))
        XCTAssertEqual(try store.load(), loaded)
    }

    func testFloatingActionCanBeAssigned() {
        XCTAssertEqual(ActionCatalog.descriptor(for: "ai", customActions: [:]).title, "AI 浮动面板")
        XCTAssertEqual(RadialWheelMath.utilityIDs.last, "ai")
    }
}

extension AITests {
    func testOldConfigurationKeepsCustomizedSkillsAndDropsOnlyUntouchedTranslation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let store = AISettingsStore(directory: directory)
        var previous = AISettings()
        previous.defaultService = "grok"
        previous.models = ["codex": "example-v1"]
        let original = AISkill.legacyTranslation
        var custom = original
        custom.id = UUID()
        custom.instruction += " 保留术语"
        previous.skills = [original, custom]
        previous.favorite = custom.id
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(previous)) as? [String: Any])
        raw.removeValue(forKey: "skillVersion")
        try JSONSerialization.data(withJSONObject: raw).write(to: store.url)
        let migrated = try store.load()
        XCTAssertFalse(migrated.skills.contains(original))
        XCTAssertTrue(migrated.skills.contains(custom))
        XCTAssertEqual(migrated.preferredSkill, custom)
        XCTAssertEqual(migrated.defaultService, "grok")
        XCTAssertEqual(migrated.models, previous.models)
        XCTAssertTrue(migrated.skills.contains { $0.name == "整理报错" })
        try store.save(migrated)
        XCTAssertEqual(try store.load(), migrated)
    }

    func testQuickSkillsVisibilityOrganizerAndServiceSettings() throws {
        var value = AISettings()
        XCTAssertFalse(value.skills.contains { $0.name == "中英互译" })
        XCTAssertEqual(value.organizeSelection.name, "整理当前文段")
        let original = "列表停输 300 毫秒再查。\n不要覆盖新结果。"
        let prompt = try XCTUnwrap(value.organizeSelection.prompt(with: original))
        XCTAssertTrue(prompt.contains("专业书面稿"))
        XCTAssertFalse(prompt.contains("编程 Agent"))
        XCTAssertTrue(prompt.hasSuffix("\n\n" + original))
        XCTAssertEqual(value.organizeSelection.output, .preview)
        XCTAssertEqual(value.quickSkills, value.skills + value.localSkills)
        value.organizer = value.skills[0].id
        value.skills[0].showInQuickPanel = false
        XCTAssertFalse(value.quickSkills.contains(value.skills[0]))
        XCTAssertEqual(value.organizeSelection, value.skills[0])
        value.skills[0].input = .clipboard
        XCTAssertEqual(value.organizeSelection, AISkill.organizeSelection)
        let custom = "local-" + UUID().uuidString
        value.paths[custom] = "/tmp/fixture-tool"
        value.skills[0].serviceID = custom
        value.setEffort("high", for: "agy")
        try value.validate()
        XCTAssertEqual(try JSONDecoder().decode(AISettings.self, from: JSONEncoder().encode(value)), value)
        value.setEffort("--help", for: "agy")
        XCTAssertThrowsError(try value.validate())
        value.setEffort("", for: "agy")
        value.paths[custom] = nil
        XCTAssertThrowsError(try value.validate())
    }
}
