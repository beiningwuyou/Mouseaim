import Foundation
import XCTest
@testable import MacMouseCore

final class FileActionTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    func testUpgradingOnlyUntouchedMenusAndNeverReinstatingRemovedActions() throws {
        let store = ConfigStore(baseDirectory: folder)
        var old = MacMouseConfiguration.default
        old.schemaVersion = 1
        old.menu[.space] = ["new", "path", "terminal"].map { FinderMenuEntry(id: $0) }
        old.menu[.many] = ["path", "filename", "rename"].map { FinderMenuEntry(id: $0) }
        old.menu[.folder] = []
        old.menu[.file] = [.init(id: "filename", level: .more, customTitle: "仅名称"), .init(id: "path", enabled: false)]
        old.keys[.front]?.hold = "mission"
        var data = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        var legacyPrefs = try XCTUnwrap(data["preferences"] as? [String: Any])
        for key in ["fileBasketEnabled", "shakeToShowBasket", "basketDragButton"] { legacyPrefs.removeValue(forKey: key) }
        data["preferences"] = legacyPrefs
        let legacy = try JSONSerialization.data(withJSONObject: data)
        try legacy.write(to: store.configFileURL)
        let migrated = store.load()
        XCTAssertEqual(migrated.schemaVersion, MacMouseConfiguration.currentSchemaVersion)
        XCTAssertEqual(migrated.menu[.space], MacMouseConfiguration.default.menu[.space])
        XCTAssertEqual(migrated.menu[.many], MacMouseConfiguration.default.menu[.many])
        XCTAssertEqual(migrated.menu[.folder], [])
        XCTAssertEqual(migrated.menu[.file], old.menu[.file])
        XCTAssertEqual(migrated.keys, MacMouseConfiguration.default.keys)
        XCTAssertEqual(migrated.keys[.front]?.hold, "none")
        XCTAssertEqual(migrated.wheels, old.wheels)
        XCTAssertEqual(migrated.sharedTools, ActionCatalog.dailyToolIDs)
        XCTAssertEqual(try Data(contentsOf: store.configFileURL), legacy)
        XCTAssertEqual(try store.importJSONData(legacy), migrated)
        var changed = migrated
        changed.menu[.many] = old.menu[.many]
        try store.save(changed)
        XCTAssertEqual(store.load(), changed)
    }

    func testFinderSnapshotExcludesRetiredKeyboardActionsButKeepsAppleShortcuts() {
        var config = MacMouseConfiguration.default
        let legacy = CustomAction(id: "old-copy", name: "旧复制", type: .shortcut, target: "⌘C")
        let reserved = CustomAction(id: "kbd-⌘B", name: "旧标识", type: .openApp, target: "Finder")
        let allowed = CustomAction(id: "note", name: "速记", type: .appleShortcut, target: "速记")
        for action in [legacy, reserved, allowed] {
            config.customActions[action.id] = action
            config.menu[.file]?.append(FinderMenuEntry(id: action.id))
        }
        let snapshot = ConfigStore(baseDirectory: folder).buildMenuSnapshot(from: config)
        let ids = snapshot.scenes["file"]?.filter(\.isCustom).map(\.id)
        XCTAssertEqual(ids, [allowed.id])
        XCTAssertTrue(config.menuEntries(for: .file).contains { $0.id == legacy.id })
    }

    func testFileToolsCatalogAndDisabledBasket() {
        var config = MacMouseConfiguration.default
        let store = ConfigStore(baseDirectory: folder)
        let snapshot = store.buildMenuSnapshot(from: config)
        for action in FinderFileAction.allCases {
            XCTAssertTrue(FinderMenuAvailability.supportedFinderBuiltInActionIDs.contains(action.rawValue))
            XCTAssertTrue(FinderActionHandoffPayload.allowedHandoffActionIDs.contains(action.rawValue))
            XCTAssertTrue(ActionCatalog.assignableActionIDs(customActions: [:]).contains(action.rawValue))
            for scene in FinderScene.allCases {
                let visible = snapshot.scenes[scene.rawValue]?.contains { $0.id == action.rawValue } == true
                XCTAssertEqual(visible, action.needsSelection ? scene != .space : scene == .space)
            }
        }
        XCTAssertTrue(config.monitorsBasketDrags)
        XCTAssertEqual(config.preferences.basketDragButton.button, .back)
        XCTAssertFalse(config.preferences.shakeToShowBasket)
        config.preferences.basketDragButton = .off
        XCTAssertFalse(config.monitorsBasketDrags)
        config.preferences.shakeToShowBasket = true
        XCTAssertTrue(config.monitorsBasketDrags)
        config.keys[.left]?.hold = "mission"
        XCTAssertTrue(config.monitorsBasketDrags, "旧版左键绑定不能阻断文件拖动")
        config.preferences.enabled = false
        XCTAssertFalse(config.monitorsBasketDrags)
        config.preferences.enabled = true
        config.keys[.left] = KeyBinding(click: "native")
        config.preferences.fileBasketEnabled = false
        XCTAssertFalse(config.monitorsBasketDrags)
        XCTAssertFalse(store.buildMenuSnapshot(from: config).scenes.values.joined().contains { $0.id == "addToBasket" })
        XCTAssertTrue(config.menuEntries(for: .file).contains { $0.id == "addToBasket" })
    }

    func testRightClickHistoryAddedOnlyToUntouchedSpaceMenus() throws {
        let store = ConfigStore(baseDirectory: folder)
        var old = MacMouseConfiguration.default
        old.schemaVersion = 2
        old.menu[.space] = ["new", "saveClipboard", "path", "favorites", "terminal"].map { FinderMenuEntry(id: $0) }
        try store.save(old)
        let migrated = store.load()
        XCTAssertEqual(migrated.menu[.space], MacMouseConfiguration.default.menu[.space])
        XCTAssertTrue(store.buildMenuSnapshot(from: migrated).scenes["space"]?.contains { $0.id == "clipboard" } == true)
        var request = FinderActionHandoffPayload(actionID: "clipboard", scene: "space",
                                                 targetDirectory: folder.path, selectedPaths: [])
        XCTAssertEqual(try validate(request).actionID, "clipboard")
        request.clipboardFormat = .txt
        XCTAssertThrowsError(try validate(request))
        old.menu[.space]?.removeFirst()
        try store.save(old)
        XCTAssertEqual(store.load().menu[.space], old.menu[.space])
        var customized = migrated
        customized.menu[.space]?.removeAll { $0.id == "clipboard" }
        try store.save(customized)
        XCTAssertEqual(store.load(), customized)
    }

    private func validate(_ payload: FinderActionHandoffPayload) throws -> ValidatedFinderHandoff {
        let decoded = try JSONDecoder().decode(FinderActionHandoffPayload.self, from: JSONEncoder().encode(payload))
        return try FinderHandoffValidator.validate(payload: decoded, expectedHandoffID: payload.handoffID)
    }

    func testFileActionsRequireSelectionsAndExplicitTransferConfirmation() throws {
        let files = ["a\nb.txt", "第二个.txt"].map { folder.appendingPathComponent($0) }
        for file in files { try Data().write(to: file) }
        for id in ["addToBasket", "moveTo", "copyTo"] {
            var request = FinderActionHandoffPayload(actionID: id, scene: "many", targetDirectory: nil,
                                                      selectedPaths: files.map(\.path))
            let valid = try validate(request)
            XCTAssertEqual(valid.selectedFileURLs.map(\.path), files.map(\.path))
            XCTAssertEqual(valid.requiresUserConfirmation, id != "addToBasket")
            request.clipboardFormat = .png
            XCTAssertThrowsError(try validate(request))
            request.clipboardFormat = nil
            request.selectedPaths = []
            XCTAssertThrowsError(try validate(request))
            request.scene = "space"
            request.targetDirectory = folder.path
            XCTAssertThrowsError(try validate(request))
        }
    }

    func testClipboardHandoffFormatAndFolderCannotRedirect() throws {
        var request = FinderActionHandoffPayload(actionID: "saveClipboard", scene: "space",
                                                  targetDirectory: folder.path, selectedPaths: [], clipboardFormat: .webp)
        let valid = try validate(request)
        XCTAssertTrue(valid.requiresUserConfirmation)
        XCTAssertEqual(valid.clipboardFormat, .webp)
        XCTAssertEqual(valid.targetDirectoryURL?.path, folder.path)
        request.selectedPaths = [folder.path]
        XCTAssertThrowsError(try validate(request))
        request.scene = "folder"
        XCTAssertNoThrow(try validate(request))
        request.targetDirectory = folder.deletingLastPathComponent().path
        XCTAssertThrowsError(try validate(request))
        request.scene = "file"
        XCTAssertThrowsError(try validate(request))
        var invalid = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        invalid["clipboardFormat"] = "../invalid"
        XCTAssertThrowsError(try JSONDecoder().decode(FinderActionHandoffPayload.self,
                                                     from: JSONSerialization.data(withJSONObject: invalid)))
    }

    func testShakeOnlyFiresOnceForFastDeliberateReversals() {
        func fireCount(_ points: [Double], interval: Double = 0.06, vertical: Double = 0) -> Int {
            var shake = BasketDragGesture(origin: .init(x: 0, y: 0), time: 0)
            return points.enumerated().filter { index, x in
                shake.update(.init(x: x, y: Double(index) * vertical), time: Double(index + 1) * interval)
            }.count
        }
        let shake: [Double] = [35, -4, 41, 0, 36, 0, 35, 0]
        XCTAssertEqual(fireCount(shake), 1)
        XCTAssertEqual(fireCount(shake, interval: 0.6), 0)
        XCTAssertEqual(fireCount(shake, vertical: 90), 0)
        XCTAssertEqual(fireCount([1, -4, 3, -5, 2, 0, 4, 0]), 0)
        XCTAssertEqual(fireCount([30, 100, 140, 129, 175, 155, 300, 280]), 0)
    }
}
