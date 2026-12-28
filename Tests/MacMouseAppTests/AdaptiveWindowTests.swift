import AppKit
import MacMouseCore
import SwiftUI
import XCTest
@testable import MacMouseApp

final class AdaptiveWindowTests: XCTestCase {
    func testRestoreOnDifferentDisplayKeepsTheWindowReachable() {
        let bounds = CGRect(x: -1420, y: 15, width: 1380, height: 840)
        let minimum = SettingsWindowLayout.minimumSize
        let restored = CGRect(x: -1000, y: 75, width: 823, height: 722)
        XCTAssertEqual(SettingsWindowLayout.restoredFrame(restored, minimum: minimum, visible: bounds), restored)
        XCTAssertFalse(SettingsWindowLayout.fitsSidebar(width: restored.width))
        XCTAssertTrue(SettingsWindowLayout.fitsSidebar(width: 964))
        let tiny = CGRect(x: -1200, y: 440, width: 360, height: 272)
        let resized = SettingsWindowLayout.restoredFrame(tiny, minimum: minimum, visible: bounds)
        XCTAssertEqual(resized.size, minimum)
        XCTAssertEqual(resized.maxY, tiny.maxY)
        XCTAssertTrue(bounds.contains(resized))
        let outside = CGRect(x: 1800, y: -600, width: 1630, height: 1050)
        XCTAssertEqual(SettingsWindowLayout.restoredFrame(outside, minimum: minimum, visible: bounds), bounds)
    }

    @MainActor
    func testSettingsNativeSplitFitsAcrossLiveResizeAndRestore() async throws {
        _ = NSApplication.shared
        let suite = "local.macmouse.resize-tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        let model = AppState(configStore: ConfigStore(baseDirectory: root), allowEventTap: false,
                             startMonitors: false, preferences: defaults)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 823, height: 722),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        defer {
            window.orderOut(nil)
            window.contentViewController = nil
            model.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        let controller = NSHostingController(rootView: MainSettingsView(appState: model))
        controller.sizingOptions = []
        window.contentViewController = controller
        window.setContentSize(CGSize(width: 823, height: 722))
        SettingsWindowLayout.constrain(window)
        window.orderBack(nil)
        window.layoutIfNeeded()
        // Check the effective frame after ordering, not the ignored
        // contentMinSize property of an Auto Layout managed window.
        window.setContentSize(CGSize(width: 499, height: 381))
        window.layoutIfNeeded()
        XCTAssertEqual(controller.view.frame.size, SettingsWindowLayout.minimumSize)
        XCTAssertEqual(window.frame.width, SettingsWindowLayout.minimumSize.width)
        func findSplit(_ view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView { return split }
            for child in view.subviews {
                if let split = findSplit(child) { return split }
            }
            return nil
        }
        for width: CGFloat in [823, 1060, 760, 964] {
            window.setContentSize(CGSize(width: width, height: 722))
            for _ in 0..<30 {
                try await Task.sleep(for: .milliseconds(20))
                window.contentView?.layoutSubtreeIfNeeded()
                if let split = findSplit(controller.view), let side = split.arrangedSubviews.first,
                   split.isSubviewCollapsed(side) != SettingsWindowLayout.fitsSidebar(width: width) { break }
            }
            let split = try XCTUnwrap(findSplit(controller.view))
            let help = try XCTUnwrap(window.toolbar?.visibleItems?.first { $0.label == "查看本页帮助" })
            XCTAssertEqual(help.toolTip, "查看「\(model.selectedSection.title)」帮助")
            let sidebar = try XCTUnwrap(split.arrangedSubviews.first)
            XCTAssertEqual(window.frame.width, width)
            let frame = split.convert(split.bounds, to: controller.view)
            XCTAssertLessThanOrEqual(frame.maxX, width + 1)
            XCTAssertGreaterThanOrEqual(frame.minX, -1)
            XCTAssertEqual(!split.isSubviewCollapsed(sidebar), SettingsWindowLayout.fitsSidebar(width: width))
        }
    }

    @MainActor
    func testStandaloneReadingPanelBlursBehindItsOwnWindowAndPassesPointerThrough() async throws {
        let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 420, height: 132),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        let backdrop = ReadingBackdrop.Backdrop(frame: try XCTUnwrap(panel.contentView).bounds)
        panel.contentView?.addSubview(backdrop)
        XCTAssertEqual(backdrop.blendingMode, .behindWindow)
        XCTAssertNil(backdrop.hitTest(CGPoint(x: 35, y: 20)))
        XCTAssertFalse(backdrop.acceptsFirstResponder)
    }

    @MainActor
    func testPaletteAppearanceKeepsItsTargetStationaryAndDoesNotTakeFocus() async throws {
        let frame = NSRect(x: 20, y: 60, width: 420, height: 132)
        let panel = NSPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        defer { panel.orderOut(nil) }
        panel.presentPalette()
        XCTAssertEqual(panel.frame, frame)
        XCTAssertFalse(panel.isKeyWindow)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            XCTAssertEqual(panel.alphaValue, 1)
        }
        for _ in 0..<30 {
            if panel.alphaValue >= 0.999 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(panel.alphaValue, 1, accuracy: 0.001)
        XCTAssertEqual(panel.frame, frame)
        panel.presentPalette()
        XCTAssertEqual(panel.alphaValue, 1, accuracy: 0.001)
    }

    @MainActor
    func testReadingPanelsUseBoundedContentAndAvoidTheInvocationPoint() async {
        let phrase = TranslationLayout(text: "Hello")
        let article = TranslationLayout(text: String(repeating: "Review this before sending.\n", count: 500))
        XCTAssertLessThan(phrase.size.height, article.size.height)
        XCTAssertLessThanOrEqual(article.size.height, 324)
        let board = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: board)
        defer { history.shutdown(); board.releaseGlobally() }
        history.setEnabled(true)
        for n in 1...15 {
            board.clearContents()
            board.setString("Example \(n)", forType: .string)
            history.recordChanges()
            if n == 3 { XCTAssertLessThan(history.panelSize.height, 300) }
        }
        XCTAssertEqual(history.panelSize.height, 448)
        let screen = CGRect(x: -1200, y: 64, width: 1170, height: 834)
        for size in [phrase.size, article.size, history.panelSize] {
            for point in [CGPoint(x: -620, y: 282), CGPoint(x: -35, y: 840), CGPoint(x: -1198, y: 67)] {
                let frame = PalettePlacement.placement(near: point, avoiding: nil, size: size,
                                                       in: screen, minimumHeight: size.height)
                XCTAssertTrue(screen.contains(frame))
                XCTAssertFalse(frame.contains(point))
            }
        }
    }
}
