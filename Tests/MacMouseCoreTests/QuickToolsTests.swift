import Foundation
import XCTest
@testable import MacMouseCore

final class QuickToolsTests: XCTestCase {
    func testShortcutTitleCanIncludeSpacesAndParentheses() throws {
        let id = UUID().uuidString
        let output = "打开 (项目 A) (\(id))\n重复 (\(id))\n空指令 ()\n错误\n"
        let entries = AppleShortcut.parse(output)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.id, id)
        XCTAssertEqual(entries.first?.name, "打开 (项目 A)")
    }

    func testLegacySettingsPreserveWheelAndEnableNewTools() throws {
        let prefs = try JSONDecoder().decode(MacMousePreferences.self, from: Data(#"{"holdDelayMs": 425}"#.utf8))
        XCTAssertTrue(prefs.clipboardHistoryEnabled)
        XCTAssertTrue(prefs.copyScreenshotImmediately)
        XCTAssertEqual(prefs.holdDelayMs, 425)
        var changed = prefs
        changed.clipboardHistoryEnabled = false
        changed.copyScreenshotImmediately = false
        XCTAssertEqual(try JSONDecoder().decode(MacMousePreferences.self, from: JSONEncoder().encode(changed)), changed)
        for id in RadialWheelMath.utilityIDs {
            XCTAssertNotNil(ActionCatalog.builtInByID[id])
            XCTAssertTrue(ActionCatalog.assignableActionIDs(customActions: [:]).contains(id))
        }
    }
}
