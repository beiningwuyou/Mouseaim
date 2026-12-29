import AppKit
import SwiftUI
import XCTest
@testable import MacMouseApp

final class PhrasePaletteTests: XCTestCase {
    @MainActor
    func testCategoryResizePreservesDraggedTopEdgeAndFitsScreen() {
        let full = PhrasePaletteLayout(count: 13, showsCategories: true)
        let filtered = PhrasePaletteLayout(count: 2, showsCategories: true)
        let display = NSRect(x: -1512, y: 30, width: 1512, height: 870)
        let anchor = NSPoint(x: -741, y: 696)
        for layout in [full, filtered, full] {
            let frame = layout.frame(topLeft: anchor, in: display)
            XCTAssertEqual(frame.minX, anchor.x)
            XCTAssertEqual(frame.maxY, anchor.y)
            XCTAssertTrue(display.contains(frame))
        }
        XCTAssertEqual(full.size.height - filtered.size.height, 11 * PhrasePaletteLayout.rowHeight)
        let long = PhrasePaletteLayout(count: 1000, showsCategories: true)
        XCTAssertEqual(long.size, PhrasePaletteLayout(count: 14, showsCategories: true).size)
        let small = NSRect(x: 40, y: 560, width: 360, height: 280)
        XCTAssertTrue(small.insetBy(dx: 12, dy: 12).contains(long.frame(topLeft: anchor, in: small)))
        XCTAssertEqual(full.size.height - PhrasePaletteLayout(count: 13, showsCategories: false).size.height,
                       PhrasePaletteLayout.categoryHeight)
    }

    @MainActor
    func testDragStripAndCategoryDoNotCopyThenWholeRowPicksLiteralText() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("phrase-palette-\(UUID())")
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        let library = PhraseLibrary(directory: directory, pasteboard: board)
        let first = Phrase(title: "第一项", text: "第一段", category: "组一", isPinned: true)
        let second = Phrase(title: "第二项", text: "  原文\n{{input}}  ", category: "组二")
        XCTAssertTrue(library.save(first))
        XCTAssertFalse(library.paletteLayout.showsCategories)
        XCTAssertTrue(library.save(second))
        XCTAssertTrue(library.paletteLayout.showsCategories)
        let originalItems = library.items
        let stamp = board.changeCount
        var messages: [String] = []
        library.onFeedback = { messages.append($0) }
        let size = library.paletteLayout.size
        let display = try XCTUnwrap(NSScreen.main).visibleFrame
        let origin = NSPoint(x: display.midX - size.width / 2, y: display.midY - size.height / 2)
        let panel = NSPanel(contentRect: NSRect(origin: origin, size: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.isRestorable = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        let host = NSHostingView(rootView: PhraseListView(library: library))
        host.sizingOptions = []
        panel.contentView = host
        panel.orderBack(nil)
        defer { panel.orderOut(nil); panel.contentView = nil }
        try await Task.sleep(for: .milliseconds(90))
        host.layoutSubtreeIfNeeded()

        var number = 0
        func click(x: CGFloat, fromTop: CGFloat) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                number += 1
                let point = NSPoint(x: x, y: size.height - fromTop)
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: number, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
                panel.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(45))
        }
        let initial = panel.frame
        // Move the actual offscreen panel in two steps. A window-relative delta
        // must not be added twice when the destination frame changes mid-drag.
        let start = NSPoint(x: initial.midX, y: initial.maxY - PhrasePaletteLayout.gripHeight / 2)
        for (type, dx, dy) in [(NSEvent.EventType.leftMouseDown, 0.0, 0.0),
                               (.leftMouseDragged, -24.0, 6.0), (.leftMouseDragged, -60.0, 20.0),
                               (.leftMouseUp, -60.0, 20.0)] {
            let location = panel.convertPoint(fromScreen: NSPoint(x: start.x + dx, y: start.y + dy))
            number += 1
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: number, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            panel.sendEvent(event)
        }
        let moved = initial.offsetBy(dx: -60, dy: 20)
        XCTAssertEqual(panel.frame, moved)
        XCTAssertEqual(board.changeCount, stamp)
        // The first category after 全部 is a button, not a drag surface.
        try await click(x: 77, fromTop: PhrasePaletteLayout.gripHeight + 14)
        XCTAssertEqual(library.selectedCategory, library.categories.first)
        XCTAssertEqual(panel.frame, moved)
        XCTAssertEqual(board.changeCount, stamp)
        XCTAssertTrue(messages.isEmpty)
        library.selectedCategory = nil
        try await Task.sleep(for: .milliseconds(60))
        // Even the trailing empty space belongs to the row. The test pasteboard
        // cannot synthesize a paste into the user's active app.
        try await click(x: size.width - 42, fromTop: PhrasePaletteLayout.gripHeight +
                        PhrasePaletteLayout.categoryHeight + 1.5 * PhrasePaletteLayout.rowHeight)
        XCTAssertEqual(board.string(forType: .string), second.text)
        XCTAssertEqual(messages.count, 1)
        XCTAssertTrue(messages.first?.contains("右键选择「粘贴」") == true, "缺少原目标时提示用鼠标粘贴")
        let editor = NSTextView()
        XCTAssertTrue(editor.readSelection(from: board))
        XCTAssertEqual(editor.string, second.text)
        XCTAssertEqual(panel.frame, moved)
        XCTAssertEqual(library.items, originalItems)
        XCTAssertEqual(PhraseLibrary(directory: directory, pasteboard: board).items, originalItems)
    }
}
