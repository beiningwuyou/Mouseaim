import MacMouseCore
import XCTest
@testable import MacMouseApp

final class AIPromptGalleryTests: XCTestCase {
    func testExamplesAreStaticAndNewDraftsArePrivateUntilConfirmed() throws {
        let templates = AIPromptTemplate.catalog
        XCTAssertEqual(Set(templates.map(\.id)).count, templates.count)
        XCTAssertEqual(Set(templates.map(\.group)), Set(AIPromptTemplate.Group.allCases))
        XCTAssertEqual(AISkill.promptTemplates.map(\.name), templates.map(\.name))
        for template in templates {
            let draft = template.draft()
            XCTAssertNotEqual(draft.id, template.draft().id)
            XCTAssertTrue(draft.isValid)
            XCTAssertFalse(draft.isLocal)
            XCTAssertEqual(draft.input, .selection)
            XCTAssertEqual(draft.output, .preview)
            XCTAssertEqual(draft.sending, .confirm)
            XCTAssertNil(draft.serviceID)
            XCTAssertTrue(AISkill.symbols.contains(draft.symbol))
            XCTAssertFalse(template.input.isEmpty || template.output.isEmpty || template.useCase.isEmpty)
            let prompt = try XCTUnwrap(draft.prompt(with: "独立选文"))
            XCTAssertTrue(prompt.hasSuffix("\n\n独立选文"))
            XCTAssertEqual(prompt.components(separatedBy: "独立选文").count, 2)
            XCTAssertFalse(prompt.contains(template.input))
            XCTAssertFalse(prompt.contains(template.output))
            let markdown = "---\nname: \(draft.name)\n---\n\(draft.instruction)\n"
            let imported = try XCTUnwrap(AISkillImport.draft(markdown, fallback: "unknown"))
            XCTAssertEqual(imported.name, draft.name)
            XCTAssertEqual(imported.instruction, draft.instruction)
            XCTAssertEqual(imported.sending, .confirm)
        }
    }

    func testUpgradePreservesCustomAndHiddenSkillsWithoutInstallingTemplates() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AISettingsStore(directory: root)
        var settings = try store.load()
        let template = try XCTUnwrap(AIPromptTemplate.catalog.first { $0.name == "整理报错" })
        var customized = template.draft()
        customized.instruction = "整理以下报错，保留行号。"
        customized.showInQuickPanel = false
        customized.sendMode = .direct
        settings.skills = [customized]
        settings.favorite = customized.id
        settings.organizer = customized.id
        try store.save(settings)
        let loaded = try store.load()
        XCTAssertEqual(loaded, settings)
        XCTAssertEqual(template.saved(in: loaded), customized)
        XCTAssertTrue(loaded.quickSkills.allSatisfy(\.isLocal))
    }

    @MainActor
    func testQuickMenuOnlyShowsEnabledSavedPrompts() throws {
        let menu = QuickSkillMenu()
        var settings = AISettings()
        func names() -> [String] {
            menu.makeMenu(settings: settings, config: .default, localOnly: false).items.compactMap { entry in
                guard case .skill(let skill) = entry.representedObject as? QuickSkillMenu.Choice, !skill.isLocal else { return nil }
                return skill.name
            }
        }
        let initial = ["整理口述", "总结要点", "提取待办", "起草回复"]
        XCTAssertEqual(names(), initial)
        XCTAssertEqual(settings.skills.last?.sending, .confirm)
        let template = try XCTUnwrap(AIPromptTemplate.catalog.first { $0.name == "提取日程" })
        var skill = template.draft()
        XCTAssertNil(template.saved(in: settings))
        settings.saveSkill(skill)
        XCTAssertEqual(names(), initial + [skill.name])
        skill.showInQuickPanel = false
        settings.saveSkill(skill)
        XCTAssertEqual(names(), initial)
        XCTAssertEqual(template.saved(in: settings), skill)
        XCTAssertTrue(SettingsSection.results(for: skill.name).contains { $0.section == .skills })
    }
}
