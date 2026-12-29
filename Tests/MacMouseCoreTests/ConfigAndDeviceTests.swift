import XCTest
@testable import MacMouseCore

final class ConfigAndDeviceTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("macmouse-config-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testSharedMouseScopeUpgradesInstalledConfigWithoutChangingBindingsOrWritingOnRead() throws {
        let store = ConfigStore(baseDirectory: tempRoot)
        XCTAssertEqual(store.load().preferences.deviceScope, .allExternalMice)
        let empty = try JSONDecoder().decode(MacMousePreferences.self, from: Data("{}".utf8))
        XCTAssertEqual(empty.deviceScope, .allExternalMice)
        var old = MacMouseConfiguration.default
        old.schemaVersion = 3
        old.preferences.deviceScope = .harpeAceOnly
        old.preferences.scrollSpeed = 70
        old.preferences.trackpadPanelEnabled = false
        old.keys[.front]?.click = "copy"
        old.keys[.middle]?.click = "paste"
        let original = try JSONEncoder().encode(old)
        try original.write(to: store.configFileURL)
        var expected = old
        expected.schemaVersion = MacMouseConfiguration.currentSchemaVersion
        expected.preferences.deviceScope = .allExternalMice
        XCTAssertEqual(store.load(), expected)
        XCTAssertEqual(try Data(contentsOf: store.configFileURL), original)
        expected.preferences.deviceScope = .harpeAceOnly
        try store.save(expected)
        XCTAssertEqual(store.load(), expected)
        XCTAssertEqual(try store.importJSONData(original), expected)
        XCTAssertEqual(store.load(), expected)
    }

    func testLegacyMiddleUpDoesNotBecomeHoldUpAndNewBindingSurvivesExport() throws {
        let store = ConfigStore(baseDirectory: tempRoot)
        var config = MacMouseConfiguration.default
        let oldBinding = Data(#"{"click":"copy","hold":"panel","drag":"spaces","left":"prev","right":"next","up":"paste","down":"undo"}"#.utf8)
        config.keys[.middle] = try JSONDecoder().decode(KeyBinding.self, from: oldBinding)
        XCTAssertEqual(config.binding(for: .middle).holdUp, "none")
        try JSONEncoder().encode(config).write(to: store.configFileURL)
        config = store.load()
        XCTAssertEqual(config.binding(for: .middle).holdUp, "none")
        XCTAssertEqual(config.binding(for: .middle).up, "none")
        XCTAssertEqual(config.binding(for: .middle).click, "copy")
        XCTAssertEqual(config.middleHoldLayout(for: .browser), config.panelLayout(for: .browser))

        config.keys[.middle]?.holdUp = "paste"
        config.keys[.middle]?.desktopSpeed = 145
        let data = try store.exportJSONData(for: config)
        XCTAssertEqual(try store.importJSONData(data), config)
        XCTAssertEqual(store.load(), config)
        XCTAssertEqual(store.load().binding(for: .middle).action(for: .up), "none")
        config.keys[.middle]?.holdUp = "none"
        try store.save(config)
        XCTAssertEqual(store.load().binding(for: .middle).holdUp, "none")
    }

    func testConfigPersistenceMenuSnapshotIncludesCustomActionsAndCascadeRemoval() throws {
        let store = ConfigStore(baseDirectory: tempRoot.appendingPathComponent("app", isDirectory: true))

        var config = MacMouseConfiguration.default
        let custom = CustomAction(id: "user1", name: "构建项目", type: .appleShortcut, target: "构建项目")
        config.customActions[custom.id] = custom
        config.keys[.back]?.click = custom.id
        config.menu[.file]?.append(FinderMenuEntry(id: custom.id, enabled: true, level: .more, customTitle: "快速构建"))
        config.wheels[.finder]?[0] = custom.id
        config.preferences.finish = .moon

        try store.save(config)
        let loaded = store.load()
        XCTAssertEqual(loaded, config)

        // Menu snapshot exported for FinderSync pasteboard includes supported built-ins AND opaque user custom actions
        // (carrying ONLY opaque id/title/enabled/level/isCustom — never shortcut/URL/command targets).
        let snapshot = store.buildMenuSnapshot(from: config)
        XCTAssertTrue(snapshot.scenes["many"]?.contains(where: { $0.id == "rename" && !$0.isCustom }) ?? false)
        XCTAssertTrue(snapshot.scenes["file"]?.contains(where: { $0.id == "user1" && $0.title == "快速构建" && $0.level == "more" && $0.isCustom }) ?? false)

        // Unsupported built-in actions (e.g. mission) are explicitly rejected by Finder menu policy
        XCTAssertFalse(FinderMenuAvailability.isSupportedInFinderMenu(actionID: "mission", customActions: config.customActions))
        XCTAssertTrue(FinderMenuAvailability.isSupportedInFinderMenu(actionID: "user1", customActions: config.customActions))

        // Removing custom action cleans up all references across keys, menus, and wheels
        var updated = loaded
        updated.removeCustomAction(id: custom.id)
        XCTAssertNil(updated.customActions[custom.id])
        XCTAssertEqual(updated.binding(for: .back).click, "none")
        XCTAssertFalse(updated.menuEntries(for: .file).contains(where: { $0.id == custom.id }))
        XCTAssertEqual(updated.wheelSlots(for: .finder)[0], "none")
    }

    /// Regression test (Run #4 Item 1):
    /// Real FinderSync `targetedURL()` returns the clicked file in item menus (e.g. targetDirectory == selected[0]).
    /// Validator must safely normalize to its parent directory when it is part of the validated selection,
    /// allow omitted targetDirectory for rename, and still strictly reject unrelated files or non-dir space targets.
    func testFinderHandoffNormalizesClickedFileTargetedURLAndSupportsCustomMenuAction() throws {
        let subFolder = tempRoot.appendingPathComponent("素材目录", isDirectory: true)
        try FileManager.default.createDirectory(at: subFolder, withIntermediateDirectories: true)
        let fileA = subFolder.appendingPathComponent("a.png")
        let fileB = subFolder.appendingPathComponent("b.png")
        let unrelated = tempRoot.appendingPathComponent("other.txt")
        try "1".write(to: fileA, atomically: true, encoding: .utf8)
        try "2".write(to: fileB, atomically: true, encoding: .utf8)
        try "3".write(to: unrelated, atomically: true, encoding: .utf8)

        // 1. Multi-select rename where targetDirectory == selected[0].path (exact FinderSync targetedURL() behavior)
        let idClicked = UUID().uuidString
        let clickedFileRename = FinderActionHandoffPayload(
            handoffID: idClicked,
            requestKind: .builtin,
            actionID: "rename",
            scene: "many",
            targetDirectory: fileA.path,
            selectedPaths: [fileA.path, fileB.path],
            createdAt: 1000
        )
        let validatedClicked = try FinderHandoffValidator.validate(payload: clickedFileRename, expectedHandoffID: idClicked, now: 1010)
        XCTAssertEqual(validatedClicked.targetDirectoryURL?.standardizedFileURL, subFolder.standardizedFileURL)
        XCTAssertEqual(validatedClicked.selectedFileURLs.count, 2)
        XCTAssertTrue(validatedClicked.requiresUserConfirmation)

        // 2. Multi-select rename with omitted targetDirectory == nil succeeds and derives parent directory
        let idOmitted = UUID().uuidString
        let omittedDirRename = FinderActionHandoffPayload(
            handoffID: idOmitted,
            requestKind: .builtin,
            actionID: "rename",
            scene: "many",
            targetDirectory: nil,
            selectedPaths: [fileA.path, fileB.path],
            createdAt: 1000
        )
        let validatedOmitted = try FinderHandoffValidator.validate(payload: omittedDirRename, expectedHandoffID: idOmitted, now: 1010)
        XCTAssertEqual(validatedOmitted.targetDirectoryURL?.standardizedFileURL, subFolder.standardizedFileURL)

        // 3. targetDirectory pointing to an unrelated file NOT in selectedPaths MUST still be rejected
        let idUnrelated = UUID().uuidString
        let unrelatedDir = FinderActionHandoffPayload(
            handoffID: idUnrelated,
            requestKind: .builtin,
            actionID: "rename",
            scene: "many",
            targetDirectory: unrelated.path,
            selectedPaths: [fileA.path, fileB.path],
            createdAt: 1000
        )
        XCTAssertThrowsError(try FinderHandoffValidator.validate(payload: unrelatedDir, expectedHandoffID: idUnrelated, now: 1010)) { err in
            if case FinderHandoffValidationError.unsafeOrNonExistentPath = err {
                // expected
            } else {
                XCTFail("Expected unsafeOrNonExistentPath, got \(err)")
            }
        }

        // 4. Blank-space new file with targetDirectory == regular file MUST be rejected
        let idSpaceFile = UUID().uuidString
        let spaceWithFile = FinderActionHandoffPayload(
            handoffID: idSpaceFile,
            requestKind: .builtin,
            actionID: "new",
            scene: "space",
            targetDirectory: fileA.path,
            selectedPaths: [],
            createdAt: 1000
        )
        XCTAssertThrowsError(try FinderHandoffValidator.validate(payload: spaceWithFile, expectedHandoffID: idSpaceFile, now: 1010))

        // 5. Folder scene uses selected folder itself as targetDirectory
        let idFolder = UUID().uuidString
        let folderNew = FinderActionHandoffPayload(
            handoffID: idFolder,
            requestKind: .builtin,
            actionID: "new",
            scene: "folder",
            targetDirectory: subFolder.path,
            selectedPaths: [subFolder.path],
            createdAt: 1000
        )
        let validatedFolder = try FinderHandoffValidator.validate(payload: folderNew, expectedHandoffID: idFolder, now: 1010)
        XCTAssertEqual(validatedFolder.targetDirectoryURL?.standardizedFileURL, subFolder.standardizedFileURL)

        // 6. Custom menu action passes with opaque ID and ALWAYS requires user confirmation
        let idCustom = UUID().uuidString
        let customReq = FinderActionHandoffPayload(
            handoffID: idCustom,
            requestKind: .customMenuAction,
            actionID: "user-1700001",
            scene: "file",
            targetDirectory: fileA.path,
            selectedPaths: [fileA.path],
            createdAt: 1000
        )
        let validatedCustom = try FinderHandoffValidator.validate(payload: customReq, expectedHandoffID: idCustom, now: 1010)
        XCTAssertEqual(validatedCustom.requestKind, .customMenuAction)
        XCTAssertEqual(validatedCustom.actionID, "user-1700001")
        XCTAssertTrue(validatedCustom.requiresUserConfirmation)
        XCTAssertEqual(validatedCustom.targetDirectoryURL?.standardizedFileURL, subFolder.standardizedFileURL)

        // 7. Malformed custom action ID (shell injection / spaces / path chars) MUST be rejected
        let idBadCustom = UUID().uuidString
        let badCustom = FinderActionHandoffPayload(
            handoffID: idBadCustom,
            requestKind: .customMenuAction,
            actionID: "user; rm -rf /",
            scene: "file",
            targetDirectory: subFolder.path,
            selectedPaths: [fileA.path],
            createdAt: 1000
        )
        XCTAssertThrowsError(try FinderHandoffValidator.validate(payload: badCustom, expectedHandoffID: idBadCustom, now: 1010)) { err in
            XCTAssertEqual(err as? FinderHandoffValidationError, .disallowedAction("user; rm -rf /"))
        }

        // 8. Built-in `content` and `app` handoffs require host confirmation/chooser (no silent read/launch)
        let idContent = UUID().uuidString
        let contentReq = FinderActionHandoffPayload(
            handoffID: idContent,
            requestKind: .builtin,
            actionID: "content",
            scene: "file",
            targetDirectory: subFolder.path,
            selectedPaths: [fileA.path],
            createdAt: 1000
        )
        let validatedContent = try FinderHandoffValidator.validate(payload: contentReq, expectedHandoffID: idContent, now: 1010)
        XCTAssertTrue(validatedContent.requiresUserConfirmation)
    }

    func testFinderHandoffValidatorRejectsDisallowedExpiredStaleAndNonExistentPayloads() throws {
        let fileA = tempRoot.appendingPathComponent("a.png")
        let fileB = tempRoot.appendingPathComponent("b.png")
        try "1".write(to: fileA, atomically: true, encoding: .utf8)
        try "2".write(to: fileB, atomically: true, encoding: .utf8)

        let id1 = UUID().uuidString
        let validRename = FinderActionHandoffPayload(
            handoffID: id1,
            actionID: "rename",
            scene: "many",
            targetDirectory: tempRoot.path,
            selectedPaths: [fileA.path, fileB.path],
            createdAt: 1000
        )
        let validated = try FinderHandoffValidator.validate(payload: validRename, expectedHandoffID: id1, now: 1020)
        XCTAssertEqual(validated.actionID, "rename")
        XCTAssertEqual(validated.selectedFileURLs.count, 2)
        XCTAssertTrue(validated.requiresUserConfirmation)

        // Blank-space menu with stale selectedPaths MUST be rejected
        let idSpace = UUID().uuidString
        let staleSpace = FinderActionHandoffPayload(
            handoffID: idSpace,
            actionID: "new",
            scene: "space",
            targetDirectory: tempRoot.path,
            selectedPaths: [fileA.path],
            createdAt: 1000
        )
        XCTAssertThrowsError(try FinderHandoffValidator.validate(payload: staleSpace, expectedHandoffID: idSpace, now: 1010)) { err in
            XCTAssertEqual(err as? FinderHandoffValidationError, .staleSelectionInBlankSpace)
        }

        // Valid blank-space new file passes and requires user confirmation
        let validSpace = FinderActionHandoffPayload(
            handoffID: idSpace,
            actionID: "new",
            scene: "space",
            targetDirectory: tempRoot.path,
            selectedPaths: [],
            createdAt: 1000
        )
        let validatedSpace = try FinderHandoffValidator.validate(payload: validSpace, expectedHandoffID: idSpace, now: 1010)
        XCTAssertEqual(validatedSpace.targetDirectoryURL?.standardizedFileURL, tempRoot.standardizedFileURL)
        XCTAssertTrue(validatedSpace.selectedFileURLs.isEmpty)
        XCTAssertTrue(validatedSpace.requiresUserConfirmation)

        // Disallowed arbitrary builtin action rejected
        let idCustom = UUID().uuidString
        let badAction = FinderActionHandoffPayload(
            handoffID: idCustom,
            requestKind: .builtin,
            actionID: "user-run-shell",
            scene: "file",
            targetDirectory: tempRoot.path,
            selectedPaths: [fileA.path],
            createdAt: 1000
        )
        XCTAssertThrowsError(try FinderHandoffValidator.validate(payload: badAction, expectedHandoffID: idCustom, now: 1010)) { err in
            XCTAssertEqual(err as? FinderHandoffValidationError, .disallowedAction("user-run-shell"))
        }

        // Expired payload rejected (> 60s)
        XCTAssertThrowsError(try FinderHandoffValidator.validate(payload: validRename, expectedHandoffID: id1, now: 1200)) { err in
            XCTAssertEqual(err as? FinderHandoffValidationError, .expiredPayload)
        }

        // Non-existent path rejected
        let idMissing = UUID().uuidString
        let missingPath = FinderActionHandoffPayload(
            handoffID: idMissing,
            actionID: "rename",
            scene: "file",
            targetDirectory: tempRoot.path,
            selectedPaths: [tempRoot.appendingPathComponent("does-not-exist.png").path],
            createdAt: 1000
        )
        XCTAssertThrowsError(try FinderHandoffValidator.validate(payload: missingPath, expectedHandoffID: idMissing, now: 1005)) { err in
            if case FinderHandoffValidationError.unsafeOrNonExistentPath = err {
                // expected
            } else {
                XCTFail("Expected unsafeOrNonExistentPath, got \(err)")
            }
        }
    }

    func testRogHarpeAceStrictMatchingAndTapGatePolicy() {
        let btHarpe = DeviceRegistry.classify(
            productName: "ROG HARPE ACE AIM LAB",
            vendorID: 0x0B05,
            productID: 0x1A96,
            transportRaw: "BluetoothLowEnergy"
        )
        XCTAssertTrue(btHarpe.isHarpeAce)
        XCTAssertEqual(btHarpe.transport, .bluetoothLowEnergy)

        let usbHarpe = DeviceRegistry.classify(
            productName: "ROG HARPE ACE AIM LAB EDITION",
            vendorID: 0x0B05,
            productID: 0x9999,
            transportRaw: "USB"
        )
        XCTAssertTrue(usbHarpe.isHarpeAce)
        XCTAssertEqual(usbHarpe.transport, .usb)

        let otherAsus = DeviceRegistry.classify(
            productName: "ROG GLADIUS III",
            vendorID: 0x0B05,
            productID: 0x1A94,
            transportRaw: "USB"
        )
        XCTAssertFalse(otherAsus.isHarpeAce)

        let logitech = DeviceRegistry.classify(
            productName: "MX Master 3S",
            vendorID: 0x046D,
            productID: 0xB034,
            transportRaw: "BluetoothLowEnergy"
        )
        let trackpad = DeviceRegistry.classify(
            productName: "Apple Internal Keyboard / Trackpad",
            vendorID: 0x05AC,
            productID: 0x0342,
            transportRaw: "SPI"
        )
        XCTAssertFalse(trackpad.isExternalMouse)

        let gateDisconnected = DeviceRegistry.evaluateTapGate(devices: [trackpad], scope: .harpeAceOnly)
        XCTAssertFalse(gateDisconnected.allowsTap)

        let gateHarpeOnly = DeviceRegistry.evaluateTapGate(devices: [trackpad, btHarpe], scope: .harpeAceOnly)
        XCTAssertEqual(gateHarpeOnly, .allow(warning: nil))

        let gateAmbiguous = DeviceRegistry.evaluateTapGate(devices: [btHarpe, logitech], scope: .harpeAceOnly)
        if case .blockAmbiguousMultipleMice = gateAmbiguous {
            // expected
        } else {
            XCTFail("Expected conservative block on multiple external mice, got \(gateAmbiguous)")
        }

        let gateAll = DeviceRegistry.evaluateTapGate(devices: [btHarpe, logitech], scope: .allExternalMice)
        if case .allow(let warning) = gateAll {
            XCTAssertNotNil(warning)
        } else {
            XCTFail("Expected allow with warning in allExternalMice mode")
        }
    }
}

extension ConfigAndDeviceTests {
    func testTrackpadPanelDefaultsOnForLegacyPreferencesAndPersistsOptOut() throws {
        let store = ConfigStore(baseDirectory: tempRoot)
        var config = MacMouseConfiguration.default
        XCTAssertTrue(config.preferences.trackpadPanelEnabled)

        let legacy = Data(#"{"holdDelayMs":250,"deviceScope":"harpeAceOnly"}"#.utf8)
        config.preferences = try JSONDecoder().decode(MacMousePreferences.self, from: legacy)
        XCTAssertTrue(config.preferences.trackpadPanelEnabled)
        XCTAssertEqual(config.preferences.holdDelayMs, 250)

        config.preferences.trackpadPanelEnabled = false
        let imported = try store.importJSONData(store.exportJSONData(for: config))
        XCTAssertEqual(imported.preferences, config.preferences)
        XCTAssertEqual(store.load().preferences, config.preferences)
    }

    func testMiddleButtonFiltersUnsupportedGesturesPerField() throws {
        var value = MacMouseConfiguration.default
        value.keys[.middle] = KeyBinding(click: "panel", hold: "pinClipboard", drag: "spaces",
                                         left: "region", right: "clipboard", up: "copy", down: "paste")
        value.keys[.middle]?.holdUp = "panel"
        let store = ConfigStore(baseDirectory: tempRoot)
        let imported = try store.importJSONData(JSONEncoder().encode(value))
        let binding = imported.binding(for: .middle)
        XCTAssertEqual(binding, KeyBinding(click: "native", hold: "pinClipboard", drag: "spaces",
                                           left: "prev", right: "clipboard"))
        XCTAssertEqual(binding.action(for: .up), "none")
        XCTAssertEqual(binding.action(for: .down), "none")
        XCTAssertEqual(store.load(), imported)
        XCTAssertEqual(imported.applyingMousePolicy(), imported)
    }

    func testLegacyKeyboardActionsCannotTakeOverMouseOrPanelBindingsAfterImport() throws {
        let store = ConfigStore(baseDirectory: tempRoot)
        let disabled = CustomAction(id: "legacy-build", name: "旧构建", type: .shortcut, target: "⌘B")
        var legacy = MacMouseConfiguration.default
        legacy.customActions[disabled.id] = disabled
        legacy.keys[.front]?.click = "kbd-⌘F"
        legacy.keys[.back]?.click = disabled.id
        legacy.keys[.middle] = KeyBinding(click: "kbd-⌘M", hold: disabled.id, drag: "spaces",
                                          left: "kbd-⌘S", right: "clipboard")
        legacy.keys[.middle]?.holdUp = "kbd-⌘B"
        legacy.usesAppPanels = true
        legacy.wheels[.global]?[0] = "kbd-⌘B"
        legacy.wheels[.global]?[1] = disabled.id
        legacy.setPanelTools([disabled.id, "kbd-⌘C", "copy"], for: .global)
        let imported = try store.importJSONData(JSONEncoder().encode(legacy))
        XCTAssertEqual(imported.binding(for: .front).click, "forward")
        XCTAssertEqual(imported.binding(for: .back).click, "back")
        XCTAssertEqual(imported.binding(for: .middle),
                       KeyBinding(click: "native", hold: "panel", drag: "spaces", left: "prev", right: "clipboard"))
        XCTAssertEqual(imported.panelLayout(for: .global).slots.prefix(2), ["none", "none"])
        XCTAssertEqual(imported.panelLayout(for: .global).tools, ["copy"])
        XCTAssertEqual(imported.customActions[disabled.id], disabled, "Keep the legacy definition available for removal or export")
        XCTAssertFalse(CustomActionType.allCases.contains(.shortcut))
        XCTAssertFalse(ActionCatalog.assignableActionIDs(customActions: imported.customActions).contains(disabled.id))
        XCTAssertEqual(store.load(), imported)
        XCTAssertEqual(imported.applyingMousePolicy(), imported)
    }

    func testDeletedCustomActionLeavesOnlyItsMiddleGesturesUnassigned() throws {
        let store = ConfigStore(baseDirectory: tempRoot)
        let custom = CustomAction(id: "user-note", name: "速记", type: .appleShortcut, target: "速记")
        var value = MacMouseConfiguration.default
        value.customActions[custom.id] = custom
        value.keys[.middle] = KeyBinding(click: "native", hold: custom.id, drag: "spaces",
                                         left: custom.id, right: "save")
        value.keys[.middle]?.holdUp = custom.id
        try store.save(value)
        value = store.load()
        XCTAssertEqual(value.binding(for: .middle).left, custom.id)
        XCTAssertEqual(value.binding(for: .middle).holdUp, custom.id)
        value.removeCustomAction(id: custom.id)
        XCTAssertEqual(value.binding(for: .middle).holdUp, "none")
        try store.save(value)
        XCTAssertEqual(store.load().binding(for: .middle),
                       KeyBinding(click: "native", hold: "none", drag: "spaces", left: "none", right: "save"))
    }

    func testOldMappingsCannotOverrideFixedButtons() throws {
        let store = ConfigStore(baseDirectory: tempRoot)
        var legacy = MacMouseConfiguration.default
        legacy.schemaVersion = 4
        legacy.keys[.left] = KeyBinding(click: "save", hold: "search", drag: "dirs")
        legacy.keys[.right] = KeyBinding(click: "close", hold: "none")
        legacy.preferences.doubleRightClickToCollect = false
        legacy.preferences.finish = .black
        legacy.keys[.middle] = KeyBinding(click: "mission", hold: "none", drag: "pan")
        legacy.keys[.middle]?.desktopSpeed = 130
        legacy.keys[.front] = KeyBinding(click: "copy", hold: "panel", drag: "dirs")
        legacy.keys[.back] = KeyBinding(click: "back", hold: "save", drag: "pan")
        let result = try store.importJSONData(JSONEncoder().encode(legacy))
        XCTAssertEqual(store.load(), result)
        XCTAssertEqual(result.preferences.finish, .moon)
        XCTAssertTrue(result.preferences.doubleRightClickToCollect)
        XCTAssertTrue(result.binding(for: .left).isPureNative)
        XCTAssertEqual(result.binding(for: .right), .init(click: "native", hold: "region"))
        XCTAssertEqual(result.panelTriggerButton, .middle)
        XCTAssertEqual(result.binding(for: .middle).desktopSpeed, 130)
        XCTAssertEqual(result.binding(for: .middle).drag, "spaces")
        XCTAssertEqual(result.binding(for: .front), .init(click: "copy", drag: "none"))
        XCTAssertEqual(result.binding(for: .back), .init(click: "back", drag: "none"))
    }
}
