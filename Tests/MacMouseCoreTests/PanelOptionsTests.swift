import Foundation
import XCTest
@testable import MacMouseCore

final class PanelOptionsTests: XCTestCase {
    private var appPanels: MacMouseConfiguration {
        var value = MacMouseConfiguration.default
        value.usesAppPanels = true
        return value
    }

    private func roundTrip(_ config: MacMouseConfiguration) throws -> MacMouseConfiguration {
        try JSONDecoder().decode(MacMouseConfiguration.self, from: JSONEncoder().encode(config))
    }

    func testSharedWheelKeepsTenSectorsAndPutsPointerActionsBeforeBrowserTools() throws {
        let expected = [
            "organize", "quickSkills", "phrases", "commands", "fullScreenshot", "fullRecord",
            "pageOCR", "translateArea", "translateObject", "clipboard"
        ]
        XCTAssertEqual(ActionCatalog.dailyToolIDs, expected)
        XCTAssertEqual(ActionCatalog.pointerTools, ["pinClipboard", "paste"])
        XCTAssertEqual(Set(ActionCatalog.sharedToolChoices).count, ActionCatalog.sharedToolChoices.count)
        XCTAssertTrue(ActionCatalog.sharedToolChoices.contains("ai"))
        XCTAssertEqual(ActionCatalog.builtInByID["phrases"]?.shortTitle, "常用 Prompt")
        for id in expected + ActionCatalog.pointerTools {
            XCTAssertNotNil(ActionCatalog.builtInByID[id])
            XCTAssertTrue(ActionCatalog.quickToolIDs.contains(id))
        }
        let config = MacMouseConfiguration.default
        XCTAssertFalse(config.usesAppPanels)
        XCTAssertEqual(config.sharedTools, expected)
        let loaded = try roundTrip(config)
        for context in PanelContext.allCases {
            let layout = loaded.panelLayout(for: context)
            XCTAssertTrue(layout.hasWheel)
            XCTAssertEqual(layout.slots, expected)
            XCTAssertEqual(layout.tools, ["pinClipboard", "paste"] + (context == .browser ? MacMouseConfiguration.browserDefaults : []))
        }
    }

    func testPointerActionsAppearOnceAndRespectEmptyLayoutsAndMiddleOverrides() throws {
        var config = MacMouseConfiguration.default
        config.sharedTools = ["pinClipboard", "clipboard", "pinClipboard"]
        config = try roundTrip(config)
        XCTAssertEqual(config.sharedTools, ["pinClipboard", "clipboard"])
        XCTAssertEqual(config.panelLayout(for: .finder).tools, ["paste"])
        XCTAssertEqual(config.panelLayout(for: .browser).tools, ["paste"] + MacMouseConfiguration.browserDefaults)

        config.keys[.middle]?.holdUp = "paste"
        let mouse = config.middleHoldLayout(for: .finder)
        XCTAssertEqual(mouse.slots.first, "paste")
        XCTAssertEqual(mouse.tools, ["pinClipboard"])
        XCTAssertEqual(config.panelLayout(for: .finder).tools, ["paste"])
        config.sharedTools = ["paste", "pinClipboard"]
        XCTAssertTrue(config.panelLayout(for: .global).tools.isEmpty)
        XCTAssertEqual(config.panelLayout(for: .browser).tools, MacMouseConfiguration.browserDefaults)

        config.sharedTools = []
        for context in PanelContext.allCases {
            let layout = config.panelLayout(for: context)
            XCTAssertFalse(layout.hasWheel)
            XCTAssertEqual(layout.tools, context == .browser ? MacMouseConfiguration.browserDefaults : [])
            XCTAssertEqual(config.middleHoldLayout(for: context), layout)
        }
        config.browserTools = []
        XCTAssertTrue(config.panelLayout(for: .browser).isEmpty)
    }

    func testCustomAIPositionAndBindingSurviveNewPromptDefault() throws {
        var custom = MacMouseConfiguration.default
        custom.sharedTools = ["organize", "quickSkills", "ai", "commands", "fullScreenshot", "fullRecord",
                              "pageOCR", "translateArea", "translateObject", "clipboard"]
        custom.keys[.back]?.click = "ai"
        var loaded = try roundTrip(custom)
        XCTAssertEqual(loaded.sharedTools, custom.sharedTools)
        XCTAssertEqual(loaded.middleHoldLayout(for: .finder).slots[2], "ai")
        loaded.sharedTools = ActionCatalog.dailyToolIDs
        XCTAssertEqual(loaded.middleHoldLayout(for: .finder).slots[2], "phrases")
        XCTAssertEqual(loaded.binding(for: .back).click, "ai")
    }

    func testCustomSevenToolOrderIsPreservedAndNewTranslationFitsInLastPosition() throws {
        var config = MacMouseConfiguration.default
        let previous = ["pageOCR", "translateArea", "ai", "commands", "fullScreenshot", "clipboard", "fullRecord"]
        config.sharedTools = previous
        config = try roundTrip(config)
        XCTAssertEqual(config.sharedTools, previous)
        config.sharedTools.append("translateObject")
        config = try roundTrip(config)
        XCTAssertEqual(config.sharedTools, previous + ["translateObject"])
        config.usesAppPanels = true
        config.setPanelTools(["translateObject"] + previous, for: .browser)
        XCTAssertEqual(config.panelLayout(for: .browser).tools, ["translateObject", "pageOCR", "translateArea", "ai", "commands"])
        config.usesAppPanels = false
        XCTAssertEqual(config.panelLayout(for: .browser).slots.prefix(8), previous + ["translateObject"])
    }

    func testLegacyConfigurationKeepsExistingWheelBindingsAndDefaultTools() throws {
        var original = MacMouseConfiguration.default
        original.wheels[.finder]?[3] = "save"
        let data = try JSONEncoder().encode(original)
        let legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(legacy["panelOverrides"])

        var loaded = try JSONDecoder().decode(MacMouseConfiguration.self, from: data)
        XCTAssertNil(loaded.panelOverrides)
        XCTAssertFalse(loaded.usesAppPanels)
        XCTAssertEqual(loaded.panelLayout(for: .finder), PanelLayout(slots: ActionCatalog.dailyToolIDs, tools: ["pinClipboard", "paste"], sharedWheel: true))
        loaded.usesAppPanels = true
        for context in PanelContext.allCases {
            let layout = loaded.panelLayout(for: context)
            XCTAssertEqual(layout.slots, original.wheelSlots(for: context))
            XCTAssertEqual(layout.tools, ["snip", "record", "commands", "clipboard", "ai"])
            XCTAssertTrue(layout.hasWheel)
        }
    }

    func testOldPerAppOverridesRemainAvailableWithoutReplacingDailyTools() throws {
        var old = appPanels
        old.setPanelTools(["path", "snip", "record"], for: .finder)
        old.editPanel(.browser) { $0.hiddenSlots = [0, 3] }
        old.assignPanelAction("undo", to: 5, for: .global)
        old.preferences.holdDelayMs = 425
        // Limit the payload to the fields that existed in 1.5.2.
        let keys = ["schemaVersion", "keys", "menu", "wheels", "panelOverrides",
                    "preferences", "rules", "customActions", "renamePreset"]
        let encoded = try JSONEncoder().encode(old)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let data = try JSONSerialization.data(withJSONObject: object.filter { keys.contains($0.key) })
        var loaded = try JSONDecoder().decode(MacMouseConfiguration.self, from: data)
        XCTAssertFalse(loaded.usesAppPanels)
        for context in PanelContext.allCases {
            XCTAssertEqual(loaded.panelLayout(for: context).slots, ActionCatalog.dailyToolIDs)
        }

        loaded.sharedTools = ["ai", "commands"]
        loaded.usesAppPanels = true
        loaded = try roundTrip(loaded)
        XCTAssertTrue(loaded.usesAppPanels)
        for context in PanelContext.allCases {
            XCTAssertEqual(loaded.panelLayout(for: context), old.panelLayout(for: context))
        }
        loaded.usesAppPanels = false
        loaded = try roundTrip(loaded)
        XCTAssertEqual(loaded.menu, old.menu)
        XCTAssertEqual(loaded.preferences.holdDelayMs, 425)
        for context in PanelContext.allCases {
            XCTAssertEqual(loaded.panelLayout(for: context).slots.prefix(2), ["ai", "commands"])
        }
    }

    func testDailyToolsFilterFileActionsKeepShortcutOrderAndRespectLimit() throws {
        var value = MacMouseConfiguration.default
        let shortcut = CustomAction(id: "user-note", name: "速记", type: .appleShortcut, target: "速记")
        let other = CustomAction(id: "user-copy", name: "复制", type: .shortcut, target: "⌘C")
        value.customActions[shortcut.id] = shortcut
        value.customActions[other.id] = other
        value.sharedTools = [
            "path", "new", "record", "snip", "missing", other.id, "ai", "ai", shortcut.id,
            "clipboard", shortcut.id, "fullRecord", "commands", "fullScreenshot", "pageOCR", "translateArea", "translateObject"
        ]
        let expected = ["ai", shortcut.id, "clipboard", "fullRecord", "commands", "fullScreenshot", "pageOCR", "translateArea", "translateObject"]
        XCTAssertEqual(value.sharedTools, expected)
        value = try roundTrip(value)
        for context in PanelContext.allCases {
            XCTAssertEqual(value.panelLayout(for: context).slots.filter { $0 != "none" }, expected)
        }
        value.removeCustomAction(id: shortcut.id)
        value = try roundTrip(value)
        XCTAssertEqual(value.sharedTools, ["ai", "clipboard", "fullRecord", "commands", "fullScreenshot", "pageOCR", "translateArea", "translateObject"])
        value.sharedTools = []
        value = try roundTrip(value)
        XCTAssertTrue(value.sharedTools.isEmpty)
        for context in PanelContext.allCases {
            XCTAssertEqual(value.panelLayout(for: context).isEmpty, context != .browser)
        }
    }

    func testEmptyToolbarAndHiddenWheelSurviveSerialization() throws {
        var config = appPanels
        config.editPanel(.finder) {
            $0.showWheel = false
            $0.hiddenSlots = [1, 6]
            $0.tools = []
        }
        config.setPanelTools(["ai", "copy", "snip"], for: .browser)
        config.editPanel(.browser) { $0.showTools = false }

        var loaded = try roundTrip(config)
        XCTAssertEqual(loaded, config)
        let options = try XCTUnwrap(loaded.panelOverrides?[.finder])
        XCTAssertEqual(options.hiddenSlots, [1, 6])
        XCTAssertTrue(options.tools.isEmpty)
        XCTAssertFalse(options.showWheel)
        XCTAssertTrue(loaded.panelLayout(for: .finder).isEmpty)
        XCTAssertEqual(loaded.panelLayout(for: .finder).slots, Array(repeating: "none", count: 8))
        XCTAssertTrue(loaded.panelLayout(for: .browser).tools.isEmpty)
        loaded.editPanel(.browser) { $0.showTools = true }
        XCTAssertEqual(loaded.panelLayout(for: .browser).tools, ["ai", "copy", "snip"])
    }

    func testChangingOtherAppsDoesNotAlterFinderOrBrowser() throws {
        let original = appPanels
        var config = original
        config.assignPanelAction("save", to: 4, for: .global)
        config.setPanelTools(["paste"], for: .global)
        config.editPanel(.global) { $0.showWheel = false }

        let loaded = try roundTrip(config)
        let layout = loaded.panelLayout(for: .global)
        XCTAssertFalse(layout.hasWheel)
        XCTAssertFalse(layout.isEmpty)
        XCTAssertEqual(layout.tools, ["paste"])
        XCTAssertEqual(loaded.wheelSlots(for: .global)[4], "save")
        for context in [PanelContext.finder, .browser] {
            XCTAssertNil(loaded.panelOverrides?[context])
            XCTAssertEqual(loaded.panelLayout(for: context), original.panelLayout(for: context))
        }

        var copied = loaded
        copied.copyPanel(from: .global, to: .browser)
        XCTAssertEqual(copied.panelLayout(for: .browser), layout)
        XCTAssertEqual(copied.wheelSlots(for: .browser), loaded.wheelSlots(for: .global))
        copied.setPanelTools(["copy"], for: .browser)
        XCTAssertEqual(copied.panelLayout(for: .global), layout)
        XCTAssertEqual(copied.panelLayout(for: .finder), original.panelLayout(for: .finder))
    }

    func testHiddenActionMovesWithItsBindingAndCanBeRestored() throws {
        var config = appPanels
        var expected = config.wheelSlots(for: .finder)
        config.editPanel(.finder) { $0.hiddenSlots = [0] }
        XCTAssertEqual(config.wheelSlots(for: .finder), expected)
        XCTAssertEqual(config.panelLayout(for: .finder).slots[0], "none")

        config.swapPanelSlots(0, 7, for: .finder)
        expected.swapAt(0, 7)
        config = try roundTrip(config)
        XCTAssertEqual(config.wheelSlots(for: .finder), expected)
        XCTAssertEqual(config.panelOptions(for: .finder).hiddenSlots, [7])
        XCTAssertEqual(config.panelLayout(for: .finder).slots[0], expected[0])
        XCTAssertEqual(config.panelLayout(for: .finder).slots[7], "none")

        config.editPanel(.finder) { $0.hiddenSlots.removeAll() }
        XCTAssertEqual(config.panelLayout(for: .finder).slots, expected)
        XCTAssertNil(config.panelOverrides)
    }

    func testEditingNormalizesUnsupportedDuplicateAndExcessToolsBeforeSaving() throws {
        var config = appPanels
        config.editPanel(.browser) {
            $0.hiddenSlots = [-1, 0, 7, 8]
            $0.tools = [
                "none", "panel", "native", "region", "pan", "spaces", "dirs", "missing", "kbd-",
                "copy", "copy", "kbd-⌘B", "paste", "ai", "snip", "record", "pinClipboard"
            ]
        }
        let loaded = try roundTrip(config)
        let saved = try XCTUnwrap(loaded.panelOverrides?[.browser])
        XCTAssertEqual(saved.hiddenSlots, [0, 7])
        XCTAssertEqual(saved.tools, ["copy", "paste", "ai", "snip", "record"])
        XCTAssertEqual(loaded.panelLayout(for: .browser).tools, saved.tools)
    }

    func testOnlyValidAssignmentRevealsTheTargetSlot() {
        var config = appPanels
        config.editPanel(.global) {
            $0.showWheel = false
            $0.hiddenSlots = [2, 4]
        }
        let hidden = config
        config.assignPanelAction("panel", to: 2, for: .global)
        config.assignPanelAction("copy", to: 8, for: .global)
        config.swapPanelSlots(-1, 4, for: .global)
        XCTAssertEqual(config, hidden)

        config.assignPanelAction("kbd-⌘B", to: 2, for: .global)
        XCTAssertEqual(config, hidden)
        config.assignPanelAction("pinClipboard", to: 2, for: .global)
        XCTAssertTrue(config.panelOptions(for: .global).showWheel)
        XCTAssertEqual(config.panelOptions(for: .global).hiddenSlots, [4])
        XCTAssertEqual(config.panelLayout(for: .global).slots[2], "pinClipboard")
        XCTAssertEqual(config.panelLayout(for: .global).slots[4], "none")
    }

    func testRemovingCustomActionClearsSavedToolsAndSlotsAcrossContexts() throws {
        var config = appPanels
        let action = CustomAction(id: "user-build", name: "构建", type: .appleShortcut, target: "构建")
        config.customActions[action.id] = action
        for context in PanelContext.allCases {
            config.assignPanelAction(action.id, to: 3, for: context)
            config.setPanelTools(context == .finder ? [action.id] : [action.id, "copy"], for: context)
        }
        config = try roundTrip(config)
        XCTAssertEqual(config.panelLayout(for: .finder).tools, [action.id])
        XCTAssertEqual(config.panelLayout(for: .finder).slots[3], action.id)

        config.removeCustomAction(id: action.id)
        let loaded = try roundTrip(config)
        XCTAssertNil(loaded.customActions[action.id])
        for context in PanelContext.allCases {
            let saved = try XCTUnwrap(loaded.panelOverrides?[context])
            XCTAssertEqual(saved.tools, context == .finder ? [] : ["copy"])
            XCTAssertEqual(loaded.wheelSlots(for: context)[3], "none")
        }
    }

    func testResetRestoresOnlyRequestedContextAndPreservesOtherSettings() throws {
        var baseline = appPanels
        baseline.preferences.scrollSpeed = 72
        baseline.keys[.front]?.click = "paste"
        baseline.setPanelTools(["undo", "save"], for: .browser)
        baseline.assignPanelAction("paste", to: 0, for: .browser)
        var config = baseline
        config.assignPanelAction("copy", to: 0, for: .finder)
        config.editPanel(.finder) {
            $0.showWheel = false
            $0.hiddenSlots = [3]
            $0.tools = []
        }
        config.resetPanel(.finder)
        XCTAssertEqual(try roundTrip(config), baseline)
        config.resetPanel(.browser)
        XCTAssertNil(config.panelOverrides)
        XCTAssertEqual(config.panelTriggerButton, .middle)
        XCTAssertEqual(config.preferences.scrollSpeed, 72)
    }
}
