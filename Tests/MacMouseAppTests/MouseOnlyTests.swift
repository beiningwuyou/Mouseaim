import AppKit
import XCTest
import MacMouseCore
@testable import MacMouseApp

final class MouseOnlyTests: XCTestCase {
    func testPasteOnlyMatchesPlainPasteInTheNativeEditMenu() {
        for pair in [("编辑","粘贴"),("編輯","貼上"),("Edit","Paste")] {
            XCTAssertTrue(NativeMenuAction.matches("paste", menu: pair.0, item: pair.1))
        }
        for pair in [("File","Paste"), ("Edit","Paste and Go"), ("编辑","粘贴并搜索"),
                     ("Edit","Paste and Match Style"), ("Edit","Paste Special…"), ("编辑","粘贴并发送")] {
            XCTAssertFalse(NativeMenuAction.matches("paste", menu: pair.0, item: pair.1))
        }
        XCTAssertFalse(NativeMenuAction.matches("save", menu: "File", item: "Save As…"))
        XCTAssertFalse(NativeMenuAction.matches("close", menu: "File", item: "Close All"))
        XCTAssertTrue(NativeMenuAction.matches("back", menu: "历史记录", item: "后退"))
        XCTAssertTrue(NativeMenuAction.matches("forward", menu: "Go", item: "Forward"))
    }

    func testMouseCommandsSurviveLegacyShortcutsWithoutRegisteringKeys() throws {
        let original = MacMouseConfiguration.default
        let bytes = try JSONEncoder().encode(original)
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String:Any])
        var prefs = try XCTUnwrap(obj["preferences"] as? [String:Any])
        prefs["pinClipboardShortcut"] = "⌃⇧P"
        obj["preferences"] = prefs
        let decoded = try JSONDecoder().decode(MacMouseConfiguration.self, from: JSONSerialization.data(withJSONObject: obj))
        XCTAssertEqual(decoded, original)
        XCTAssertFalse(CustomActionType.allCases.contains(.shortcut))
        XCTAssertTrue(CustomActionType.allCases.contains(.appleShortcut))
        XCTAssertFalse(ActionCatalog.descriptor(for: "kbd-⌘V", customActions: [:]).title.contains("⌘"))
    }

    @MainActor
    func testSevenItemBrowserStripFitsTheWindowAndHitTargetsAgree() {
        var config = MacMouseConfiguration.default
        config.browserTools = MacMouseConfiguration.browserDefaults + [BrowserTool("Notion").id, BrowserTool("Obsidian").id]
        let layout = config.panelLayout(for: .browser)
        XCTAssertEqual(layout.tools.count, 7)
        let width = RadialWheelMath.utilityWidth * Double(layout.tools.count)
        XCTAssertGreaterThanOrEqual(layout.panelSize.width, width)
        for n in layout.tools.indices {
            let p = Point2D(x: (Double(n) + 0.5) * RadialWheelMath.utilityWidth - width/2,
                            y: RadialWheelMath.utilityTop + RadialWheelMath.utilityHeight/2)
            XCTAssertEqual(RadialWheelMath.actionIndex(from: .init(x: 0, y: 0), to: p, layout: layout), layout.slots.count+n)
        }
    }
}
