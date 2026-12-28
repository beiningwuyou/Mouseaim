import MacMouseCore
import XCTest
@testable import MacMouseApp

final class BrowserToolbarTests: XCTestCase {
    func testLabelsAreScopedAndOmitVariablePermissionText() {
        XCTAssertEqual(BrowserToolbar.actionID(name: "Obsidian Web Clipper\n有权访问此网站", inExtensions: true),
                       BrowserTool("Obsidian Web Clipper").id)
        XCTAssertNil(BrowserToolbar.actionID(name: "关闭窗口", inExtensions: false))
        XCTAssertNil(BrowserToolbar.actionID(name: "https://private.example", inExtensions: true))
        XCTAssertEqual(BrowserToolbar.actionID(name: "扩展程序", inExtensions: false), "browserExtensions")
        XCTAssertEqual(BrowserToolbar.actionID(name: "Translate this page", inExtensions: false), "translatePage")
        XCTAssertEqual(BrowserToolbar.actionID(name: "剪藏", inExtensions: true), BrowserTool("剪藏").id)
    }

    func testUnpinnedShortcutIsBrowserScopedAndRequiresModifier() throws {
        var config = MacMouseConfiguration.default
        let id = BrowserTool("Web Clipper").id
        let chrome = "com.google.Chrome"
        config.browserTools = [id]
        config.setBrowserShortcut("F", id: id, in: chrome)
        XCTAssertNil(config.browserShortcut(id, in: chrome))
        config.setBrowserShortcut("⌘⇧K", id: id, in: chrome)
        XCTAssertEqual(config.forBrowserWindow([], bundle: chrome).browserRow, [id])
        XCTAssertEqual(config.forBrowserWindow([], bundle: "com.apple.Safari").browserRow, [])
        XCTAssertNil(config.browserShortcut(id, in: "com.apple.Safari"))
        config.setBrowserShortcut(nil, id: id, in: chrome)
        XCTAssertNil(config.browserShortcuts)
    }

    func testOnlyCurrentWindowExtensionsAreInRowAndChoicePersists() throws {
        let notion = BrowserTool("Notion Web Clipper")
        let obsidian = BrowserTool("Obsidian Web Clipper")
        var config = MacMouseConfiguration.default
        XCTAssertEqual(config.forBrowserWindow([notion, obsidian]).browserRow,
                       ["translatePage", "url", "browserExtensions", notion.id, obsidian.id])
        config.browserTools = [obsidian.id, "url", notion.id, "url", "copy"]
        let saved = try JSONDecoder().decode(MacMouseConfiguration.self, from: JSONEncoder().encode(config))
        let layout = saved.forBrowserWindow([notion]).panelLayout(for: .browser)
        XCTAssertEqual(layout.tools, ["url", notion.id])
        XCTAssertTrue(saved.panelLayout(for: .global).tools.isEmpty)
        XCTAssertTrue(saved.panelLayout(for: .finder).tools.isEmpty)
        XCTAssertEqual(saved.forBrowserWindow([obsidian]).browserRow, [obsidian.id, "url"])
        XCTAssertEqual(BrowserFamily.match("com.google.Chrome"), .chrome)
        XCTAssertNil(BrowserFamily.match("com.google.Chrome.helper"))
    }
}
