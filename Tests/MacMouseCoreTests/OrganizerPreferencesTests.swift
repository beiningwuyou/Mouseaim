import XCTest
@testable import MacMouseCore

final class OrganizerPreferencesTests: XCTestCase {
    func testOlderSettingsLoadWithoutOverridingAnExplicitSkill() throws {
        var saved = AISettings()
        saved.organizer = saved.skills[0].id
        let legacy = try JSONEncoder().encode(saved)
        var reopened = try JSONDecoder().decode(AISettings.self, from: legacy)
        XCTAssertNil(reopened.organizerPreferences)
        XCTAssertEqual(reopened.organizeSelection, saved.skills[0])
        reopened.organizer = nil
        XCTAssertEqual(reopened.organizeSelection, AISkill.organizeSelection)
        XCTAssertTrue(reopened.organizeSelection.instruction.contains("专业书面稿"))
    }

    func testAllWritingOptionsPreserveIdentityAndAppendSelectionOnce() throws {
        let text = "测试 15 次，不能认定因果。{{input}}"
        var value = AISettings()
        var prefs = OrganizerPreferences()
        prefs.discipline = "  计算机视觉  "
        prefs.requirements = "保留英文缩写与原有图号。"
        var prompts = Set<String>()
        for style in OrganizerPreferences.Style.allCases {
            for detail in OrganizerPreferences.Detail.allCases {
                prefs.style = style
                prefs.detail = detail
                value.organizerPreferences = prefs.normalized
                try value.validate()
                let skill = value.organizeSelection
                XCTAssertEqual(skill.id, AISkill.organizeSelection.id)
                XCTAssertEqual(skill.input, .selection)
                XCTAssertEqual(skill.output, .preview)
                let prompt = try XCTUnwrap(skill.prompt(with: text))
                XCTAssertTrue(prompt.contains("「计算机视觉」"))
                XCTAssertTrue(prompt.contains(prefs.requirements))
                XCTAssertTrue(prompt.hasSuffix("\n\n" + text))
                XCTAssertEqual(prompt.components(separatedBy: text).count, 2)
                XCTAssertEqual(prompt.contains("尽量不超过原文长度"), detail == .brief)
                XCTAssertEqual(prompt.contains("编程 Agent"), style == .programming)
                XCTAssertTrue(prompts.insert(prompt).inserted)
            }
        }
    }

    func testAcademicRequirementsStayLocalAndDoNotLeakIntoOtherSkills() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var preferences = OrganizerPreferences()
        preferences.style = .academic
        preferences.discipline = "社会学"
        preferences.requirements = "必要时使用 APA 格式，不补文献。"
        var settings = AISettings()
        settings.organizerPreferences = preferences
        let store = AISettingsStore(directory: dir)
        try store.save(settings)
        let restored = try store.load()
        XCTAssertEqual(restored, settings)
        XCTAssertTrue(restored.organizeSelection.instruction.contains("不要杜撰文献"))
        settings.organizer = settings.skills[0].id
        XCTAssertEqual(settings.organizeSelection, settings.skills[0])
        XCTAssertFalse(settings.organizeSelection.instruction.contains("社会学"))
        XCTAssertFalse(String(decoding: try ConfigStore(baseDirectory: dir).exportJSONData(for: .default),
                              as: UTF8.self).contains(preferences.requirements))
    }

    func testInvalidCustomFieldsCannotDuplicateInputOrCorruptSavedPreferences() throws {
        var settings = AISettings()
        var prefs = OrganizerPreferences()
        for invalid in ["{{input}}", "前缀{{input}}", String(repeating: "字", count: 1501)] {
            prefs.requirements = invalid
            settings.organizerPreferences = prefs
            XCTAssertThrowsError(try settings.validate())
        }
        prefs.requirements = ""
        for invalid in ["第一行\n第二行", "{{input}}", String(repeating: "a", count: 61)] {
            prefs.discipline = invalid
            settings.organizerPreferences = prefs
            XCTAssertThrowsError(try settings.validate())
        }
    }
}
