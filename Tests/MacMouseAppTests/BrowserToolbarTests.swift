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

    func testLegacyShortcutCannotExposeAnUnavailableExtension() throws {
        var config = MacMouseConfiguration.default
        let id = BrowserTool("Web Clipper").id
        let chrome = "com.google.Chrome"
        config.browserTools = [id]
        config.browserShortcuts = [chrome: [id: "⌘⇧K"]]
        XCTAssertEqual(config.forBrowserWindow([], bundle: chrome).browserRow, [])
        XCTAssertEqual(config.forBrowserWindow([], bundle: "com.apple.Safari").browserRow, [])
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
        XCTAssertEqual(layout.tools, ["pinClipboard", "paste", "url", notion.id])
        XCTAssertEqual(saved.panelLayout(for: .global).tools, ActionCatalog.pointerTools)
        XCTAssertEqual(saved.panelLayout(for: .finder).tools, ActionCatalog.pointerTools)
        XCTAssertEqual(saved.forBrowserWindow([obsidian]).browserRow, [obsidian.id, "url"])
        XCTAssertEqual(BrowserFamily.match("com.google.Chrome"), .chrome)
        XCTAssertNil(BrowserFamily.match("com.google.Chrome.helper"))
    }
}
