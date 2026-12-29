import Foundation
import XCTest
@testable import MacMouseCore

final class LocalSkillTests: XCTestCase {
    func testOldSettingsGetLocalExamplesWithoutChangingTheirAIChoices() throws {
        var old = AISettings()
        old.skills = [AISkill.defaults[2]]
        old.skills[0].showInQuickPanel = false
        old.defaultService = "codex"
        old.favorite = old.skills[0].id
        let data = try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("savedLocalSkills"))
        var loaded = try JSONDecoder().decode(AISettings.self, from: data)
        XCTAssertEqual(loaded.localSkills, AISkill.localDefaults)
        XCTAssertEqual(loaded.quickSkills, AISkill.localDefaults)
        XCTAssertEqual(loaded.preferredSkill, old.skills[0])
        for skill in loaded.localSkills {
            XCTAssertTrue(skill.isValid)
            XCTAssertNil(skill.prompt(with: "本机输入"))
            XCTAssertNil(loaded.service(for: skill, available: AIPoint.supported))
        }
        loaded.localSkills = []
        let empty = try JSONDecoder().decode(AISettings.self, from: JSONEncoder().encode(loaded))
        XCTAssertEqual(empty.skills, old.skills)
        XCTAssertTrue(empty.localSkills.isEmpty)
        XCTAssertTrue(empty.quickSkills.isEmpty)
    }

    func testLocalEditsPinVisibilityRemovalAndSaveIsolation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AISettingsStore(directory: dir)
        var settings = AISettings()
        let original = settings.skills
        var recipe = AISkill(operations: [.removeBlankLines, .uniqueLines, .numberedList])
        recipe.name = "整理名单"
        settings.saveSkill(recipe)
        settings.pinnedLocalID = recipe.id
        try store.save(settings)
        settings = try store.load()
        XCTAssertEqual(settings.pinnedLocalSkill, recipe)
        recipe.operations?.swapAt(0, 1)
        recipe.input = .clipboard
        recipe.output = .copy
        settings.saveSkill(recipe)
        XCTAssertEqual(settings.pinnedLocalSkill, recipe)
        recipe.showInQuickPanel = false
        settings.saveSkill(recipe)
        XCTAssertNil(settings.pinnedLocalID)
        XCTAssertFalse(settings.quickSkills.contains(recipe))
        settings.removeSkill(recipe)
        try store.save(settings)
        XCTAssertEqual(try store.load().localSkills, AISkill.localDefaults)
        XCTAssertEqual(settings.skills, original)
    }

    func testLocalRecipesCannotReferenceAIEndpointsOrMasqueradeAsPrompts() throws {
        var settings = AISettings()
        var local = AISkill.localDefaults[0]
        local.serviceID = "codex"
        XCTAssertFalse(local.isValid)
        local.serviceID = nil
        local.instruction = "整理内容"
        XCTAssertFalse(local.isValid)
        XCTAssertNil(local.prompt(with: "文字"))
        local.instruction = ""
        local.input = .manual
        local.output = .replace
        XCTAssertFalse(local.isValid)
        local.output = .preview
        local.operations = []
        XCTAssertFalse(local.isValid)
        local.operations = Array(repeating: .uppercase, count: 9)
        XCTAssertFalse(local.isValid)
        settings.skills = [AISkill.localDefaults[1]]
        settings.localSkills = []
        XCTAssertThrowsError(try settings.validate())
        settings.skills = []
        settings.localSkills = [AISkill.defaults[1]]
        XCTAssertThrowsError(try settings.validate())
        for template in AISkill.promptTemplates {
            XCTAssertEqual(template.sending, .confirm)
            XCTAssertTrue(template.prompt(with: "原文")?.hasSuffix("原文") == true)
        }
    }

    func testCommonPhraseAndLocalActionAreIndependentOfTheDefaultTenSlots() throws {
        var config = MacMouseConfiguration.default
        XCTAssertEqual(config.sharedTools.count, 10)
        XCTAssertFalse(config.preferences.clipboardHistoryEnabled)
        for id in ["phrases", "localSkill"] {
            XCTAssertTrue(ActionCatalog.quickToolIDs.contains(id))
            XCTAssertTrue(ActionCatalog.assignableActionIDs(customActions: [:]).contains(id))
        }
        config.sharedTools = ["phrases", "clipboard", "localSkill", "phrases", "quickSkills"]
        config.keys[.middle]?.holdUp = "localSkill"
        config.keys[.back]?.click = "phrases"
        config = try JSONDecoder().decode(MacMouseConfiguration.self, from: JSONEncoder().encode(config)).applyingMousePolicy()
        XCTAssertEqual(config.sharedTools, ["phrases", "clipboard", "localSkill", "quickSkills"])
        XCTAssertEqual(config.panelLayout(for: .global).slots.first, "phrases")
        XCTAssertEqual(config.middleHoldLayout(for: .global).slots.first, "localSkill")
        XCTAssertEqual(config.binding(for: .back).click, "phrases")
        config.usesAppPanels = true
        config.assignPanelAction("phrases", to: 3, for: .browser)
        config.setPanelTools(["localSkill", "clipboard"], for: .browser)
        XCTAssertEqual(config.panelLayout(for: .browser).slots[3], "phrases")
        XCTAssertEqual(config.panelLayout(for: .browser).tools, ["localSkill", "clipboard"])
    }
}
