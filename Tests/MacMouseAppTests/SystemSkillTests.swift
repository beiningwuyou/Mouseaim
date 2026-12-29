import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

final class SystemSkillTests: XCTestCase {
    func testOldConfigurationsKeepTheirPanelAndOptInSeparately() throws {
        var config = MacMouseConfiguration.default
        config.sharedTools = ["clipboard", "quickSkills", "ai"]
        let previous = try JSONEncoder().encode(config)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: previous) as? [String: Any])
        XCTAssertNil(object["systemSkillActionIDs"])
        var loaded = try JSONDecoder().decode(MacMouseConfiguration.self, from: previous)
        XCTAssertTrue(loaded.systemSkillIDs.isEmpty)
        loaded.systemSkillIDs = ["mission", "pageOCR", "search", "mission"]
        loaded = try JSONDecoder().decode(MacMouseConfiguration.self, from: JSONEncoder().encode(loaded))
        XCTAssertEqual(loaded.systemSkillIDs, ["mission", "pageOCR", "search"])
        XCTAssertEqual(loaded.sharedTools, config.sharedTools)
        XCTAssertEqual(loaded.wheels, config.wheels)
        XCTAssertEqual(loaded.keys, config.keys)
        loaded.systemSkillIDs = []
        XCTAssertEqual(loaded, config)
    }

    func testImportedReferencesCannotReopenThePanelOrInvokeUnrelatedActions() throws {
        var config = MacMouseConfiguration.default
        let builtIns = MacMouseConfiguration.systemSkillBuiltIns
        XCTAssertEqual(Set(builtIns).count, builtIns.count)
        XCTAssertTrue(builtIns.allSatisfy(config.supportsSystemSkill))
        let forbidden = ["panel", "quickSkills", "localSkill", "phrases", "ai", "organize", "record", "fullRecord",
                         "new", "terminal", "saveClipboard", "moveTo", "missing", "kbd-⌘V", "extension:Test"]
        let data = try JSONEncoder().encode(config)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["systemSkillActionIDs"] = forbidden + builtIns + builtIns
        config = try JSONDecoder().decode(MacMouseConfiguration.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(config.systemSkillIDs, builtIns)
        for id in ["search", "quickSkills", "kbd-⌘V", "extension:Test"] {
            config.customActions[id] = CustomAction(id: id, name: "同名动作", type: .appleShortcut, target: "有效动作")
            XCTAssertFalse(config.supportsSystemSkill(id))
        }
        XCTAssertFalse(config.systemSkillIDs.contains("search"))
    }

    func testCustomActionReferencesFollowEditsAndDeletion() throws {
        let actions: [CustomAction] = [
            .init(id: "find", name: "查找", type: .appleShortcut, target: "查找"),
            .init(id: "link", name: "打开网站", type: .openURL, target: "https://example.org/docs"),
            .init(id: "notes", name: "备忘录", type: .openApp, target: "com.apple.Notes"),
            .init(id: "task", name: "速记", type: .appleShortcut, target: UUID().uuidString)
        ]
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(baseDirectory: directory)
        var config = MacMouseConfiguration.default
        for action in actions {
            config.customActions[action.id] = action
            config.systemSkillIDs.append(action.id)
        }
        try store.save(config)
        config = store.load()
        XCTAssertEqual(config.systemSkillIDs, actions.map(\.id))
        config.customActions["find"]?.target = "查找下一个"
        XCTAssertTrue(config.systemSkillIDs.contains("find"))
        config.systemSkillIDs.removeAll { $0 == "link" }
        XCTAssertEqual(config.customActions["link"], actions[1])
        config.removeCustomAction(id: "task")
        config.customActions["task"] = actions[3]
        XCTAssertEqual(config.systemSkillIDs, ["find", "notes"])
        config.customActions["find"]?.target = "-invalid"
        config.customActions["notes"]?.id = "different"
        XCTAssertTrue(config.systemSkillIDs.isEmpty)
    }

    func testInvalidTargetsAreNotOffered() {
        var config = MacMouseConfiguration.default
        let invalid: [(CustomActionType, String)] = [
            (.openURL, "file:///tmp/example"), (.openURL, "https://"), (.openURL, "example.org"),
            (.openApp, "../Elsewhere"), (.appleShortcut, " \n "), (.shortcut, "invalid"), (.shortcut, "⌘F")
        ]
        for (type, target) in invalid {
            config.customActions["item"] = .init(id: "item", name: "测试", type: type, target: target)
            config.systemSkillIDs = ["item"]
            XCTAssertTrue(config.systemSkillIDs.isEmpty, target)
        }
    }

    @MainActor
    func testQuickMenuSeparatesSystemActionsAndKeepsLocalOnlyIsolated() async {
        let builder = QuickSkillMenu()
        var settings = AISettings()
        settings.skills = [AISkill.defaults[0]]
        settings.localSkills = [AISkill.localDefaults[0], AISkill.localDefaults[1]]
        settings.localSkills[1].showInQuickPanel = false
        var config = MacMouseConfiguration.default
        let normal = builder.makeMenu(settings: settings, config: config, localOnly: false)
        XCTAssertNil(normal.item(withTitle: "系统操作"))
        config.customActions["custom"] = .init(id: "custom", name: "查找", type: .appleShortcut, target: "查找")
        config.systemSkillIDs = ["pageOCR", "custom", "search"]
        let all = builder.makeMenu(settings: settings, config: config, localOnly: false)
        XCTAssertNotNil(all.item(withTitle: "系统操作"))
        XCTAssertNotNil(all.item(withTitle: "AI 提示词"))
        XCTAssertNotNil(all.item(withTitle: "本机处理"))
        let ids = all.items.compactMap { item -> String? in
            guard case .system(let id) = item.representedObject as? QuickSkillMenu.Choice else { return nil }
            return id
        }
        XCTAssertEqual(ids, config.systemSkillIDs)
        XCTAssertNotNil(all.item(withTitle: "查找"))
        let local = builder.makeMenu(settings: settings, config: config, localOnly: true)
        XCTAssertNil(local.item(withTitle: "系统操作"))
        XCTAssertNil(local.item(withTitle: "AI 提示词"))
        let shown = local.items.compactMap { item -> AISkill? in
            guard let choice = item.representedObject as? QuickSkillMenu.Choice else { return nil }
            switch choice {
            case .skill(let skill): return skill
            case .customize: return nil
            case .aiPanel, .system:
                XCTFail("本机处理菜单包含了其他操作")
                return nil
            }
        }
        XCTAssertEqual(shown, [settings.localSkills[0]])
    }

    @MainActor
    func testPanelToolsRouteBackToAppStateWithoutRunningThem() async {
        let config = MacMouseConfiguration.default
        for id in ["fileBasket", "favorites", "snip", "pageOCR", "translateArea", "translateObject"] {
            XCTAssertTrue(config.supportsSystemSkill(id))
            var invoked: [String] = []
            SystemActionExecutor.execute(actionID: id, config: config) { invoked.append($0) }
            XCTAssertEqual(invoked, [id])
        }
    }
}
