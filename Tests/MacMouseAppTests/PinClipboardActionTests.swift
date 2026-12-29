import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

final class PinClipboardActionTests: XCTestCase {
    private let action = "pinClipboard"

    func testPinIsOnTheDefaultMouseStripAndOptionalForBothSideButtons() {
        let descriptor = ActionCatalog.descriptor(for: action, customActions: [:])
        XCTAssertEqual(descriptor.title, "贴出剪贴板图片")
        XCTAssertTrue(descriptor.matchesActionSearch("贴图"))
        XCTAssertTrue(descriptor.matchesActionSearch("剪贴板"))
        for target in [MouseBindingTarget.frontClick, .backClick] {
            XCTAssertTrue(target.choices(in: .default).contains(action))
        }
        XCTAssertTrue(ActionCatalog.sharedToolChoices.contains(action))
        XCTAssertFalse(MacMouseConfiguration.default.sharedTools.contains(action))
        for context in PanelContext.allCases {
            let layout = MacMouseConfiguration.default.panelLayout(for: context)
            XCTAssertEqual(layout.tools.prefix(2), [action, "paste"])
            XCTAssertEqual((layout.slots + layout.tools).filter { $0 == action }.count, 1)
        }
        XCTAssertEqual(MouseBindingTarget.frontClick.actionID(in: .default), "forward")
        XCTAssertEqual(MouseBindingTarget.backClick.actionID(in: .default), "back")
    }

    @MainActor
    func testPinBindingsSurviveExportAndReachQuickTools() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(baseDirectory: directory)
        var config = MacMouseConfiguration.default
        config.keys[.front]?.click = action
        config.keys[.back]?.click = action
        config.sharedTools[3] = action
        config.assignPanelAction(action, to: 5, for: .browser)
        config.setPanelTools([action, "clipboard"], for: .global)
        var saved = try store.importJSONData(store.exportJSONData(for: config))
        XCTAssertFalse(saved.preferences.clipboardHistoryEnabled)
        XCTAssertEqual(saved.middleHoldLayout(for: .finder).slots[3], action)
        XCTAssertEqual(saved.middleHoldLayout(for: .finder).tools, ["paste"])
        saved.usesAppPanels = true
        XCTAssertEqual(saved.panelLayout(for: .browser).slots[5], action)
        XCTAssertEqual(saved.panelLayout(for: .global).tools, [action, "clipboard"])
        for target in [MouseBindingTarget.frontClick, .backClick] {
            XCTAssertEqual(target.actionID(in: saved), action)
        }
        var received: [String] = []
        SystemActionExecutor.execute(actionID: action, config: saved) { received.append($0) }
        XCTAssertEqual(received, [action])
    }

    @MainActor
    func testPinningDoesNotRequireOrPopulateClipboardHistory() async throws {
        let board = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: board)
        defer { history.shutdown(); board.releaseGlobally() }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 14, pixelsHigh: 7,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        memset(try XCTUnwrap(bitmap.bitmapData), 255, bitmap.bytesPerRow * bitmap.pixelsHigh)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        board.clearContents()
        XCTAssertTrue(board.setData(data, forType: .png))
        let stamp = board.changeCount
        var widths: [Int] = []
        history.onPin = { image, _ in widths.append(image.width) }
        history.pinCurrentImage()
        XCTAssertEqual(widths, [14])
        XCTAssertEqual(board.changeCount, stamp)
        XCTAssertFalse(history.enabled)
        XCTAssertTrue(history.results.isEmpty)

        // Unlike a history picker, the command must never fall back to an older
        // image if the clipboard now contains text.
        board.clearContents()
        XCTAssertTrue(board.setString("current text", forType: .string))
        var feedback: [String] = []
        history.onFeedback = { feedback.append($0) }
        history.pinCurrentImage()
        XCTAssertEqual(widths, [14])
        XCTAssertEqual(feedback.count, 1)
        XCTAssertEqual(board.string(forType: .string), "current text")
        XCTAssertTrue(history.results.isEmpty)
    }
}
