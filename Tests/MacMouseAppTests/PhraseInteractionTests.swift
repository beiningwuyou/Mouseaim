import AppKit
import SwiftUI
import XCTest
@testable import MacMouseApp

private struct PhraseSettingsFixture: View {
    @ObservedObject var library: PhraseLibrary
    var query = ""

    var body: some View {
        PhraseSettingsRows(library: library, rows: library.matching(query, category: library.selectedCategory),
                           category: library.selectedCategory, query: query) { _ in
            XCTFail("拖动时不应打开编辑器")
        } actions: { _ in EmptyView() }
    }
}

final class PhraseInteractionTests: XCTestCase {
    @MainActor
    func testGripCancelsOutsideThenMovesOneRowWithoutCopying() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("phrase-drag-\(UUID())")
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: directory)
        }
        board.clearContents()
        XCTAssertTrue(board.setString("原有内容", forType: .string))
        let stamp = board.changeCount
        let library = PhraseLibrary(directory: directory, pasteboard: board)
        library.onFeedback = { message in XCTFail("拖动不应触发复制或粘贴通知：\(message)") }
        let first = Phrase(title: "甲", text: "A", category: "沟通")
        let second = Phrase(title: "乙", text: "B", category: "沟通")
        let third = Phrase(title: "丙", text: "C", category: "沟通")
        for phrase in [third, second, first] { XCTAssertTrue(library.save(phrase)) }
        library.selectedCategory = first.category

        // Keep SwiftUI rows laid out behind the desktop without taking focus.
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 448, height: 456),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.ignoresMouseEvents = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        let host = NSHostingView(rootView: PhraseSettingsFixture(library: library))
        host.sizingOptions = []
        panel.contentView = host
        panel.orderBack(nil)
        defer { panel.orderOut(nil); panel.contentView = nil }

        func grip(_ phrase: Phrase, in view: NSView) -> NSView? {
            if view.identifier?.rawValue == "MacMouse.PhraseGrip.\(phrase.id.uuidString)" { return view }
            for child in view.subviews {
                if let match = grip(phrase, in: child) { return match }
            }
            return nil
        }
        for _ in 0..<50 {
            host.layoutSubtreeIfNeeded()
            if grip(second, in: host)?.visibleRect.isEmpty == false { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let source = try XCTUnwrap(grip(first, in: host))
        let target = try XCTUnwrap(grip(second, in: host))
        let start = source.convert(NSPoint(x: source.bounds.midX, y: source.bounds.midY), to: nil)
        let frame = target.convert(target.bounds, to: nil)
        // Window coordinates grow upward. Drop in the lower half of the next row.
        let drop = NSPoint(x: frame.midX, y: frame.minY + frame.height / 4)
        XCTAssertLessThan(drop.y, start.y)
        let hit = host.hitTest(host.superview?.convert(start, from: nil) ?? start)
        guard hit === source else { return XCTFail("拖动起点未命中手柄：\(String(describing: hit))") }

        var number = 0
        func send(_ type: NSEvent.EventType, at point: NSPoint) throws {
            number += 1
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, eventNumber: number, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
            panel.sendEvent(event)
        }
        for outside in [true, false] {
            try send(.leftMouseDown, at: start)
            try send(.leftMouseDragged, at: drop)
            XCTAssertEqual(library.items, [first, second, third], "松开手柄前不应提交排序")
            let end = outside ? NSPoint(x: -40, y: drop.y) : drop
            if outside { try send(.leftMouseDragged, at: end) }
            try send(.leftMouseUp, at: end)
            let expected = outside ? [first, second, third] : [second, first, third]
            XCTAssertEqual(library.visibleItems, expected)
            XCTAssertEqual(PhraseLibrary(directory: directory, pasteboard: board).items, expected)
            XCTAssertEqual(library.selectedCategory, first.category)
            XCTAssertEqual(board.changeCount, stamp)
            XCTAssertEqual(board.string(forType: .string), "原有内容")
        }

        // A long list should scroll while holding at its edge. No OS-level events are posted.
        for i in 1...16 {
            XCTAssertTrue(library.save(Phrase(title: "条目\(i)", text: "示例", category: first.category)))
        }
        library.selectedCategory = first.category
        try await Task.sleep(for: .milliseconds(80))
        host.layoutSubtreeIfNeeded()
        let head = try XCTUnwrap(library.visibleItems.first)
        let handle = try XCTUnwrap(grip(head, in: host))
        let clip = try XCTUnwrap(handle.enclosingScrollView?.contentView)
        let visible = clip.convert(clip.bounds, to: nil)
        let top = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
        let edge = NSPoint(x: top.x, y: visible.minY + 8)
        XCTAssertTrue(visible.contains(top))
        // Filtering must cancel tracking even if the source handle survives the change.
        let beforeFilter = library.items
        try send(.leftMouseDown, at: top)
        try send(.leftMouseDragged, at: edge)
        host.rootView = PhraseSettingsFixture(library: library, query: "条目")
        try await Task.sleep(for: .milliseconds(75))
        try send(.leftMouseDragged, at: edge)
        try send(.leftMouseUp, at: edge)
        XCTAssertEqual(library.items, beforeFilter)
        host.rootView = PhraseSettingsFixture(library: library)
        try await Task.sleep(for: .milliseconds(75))
        let previous = clip.bounds.origin
        try send(.leftMouseDown, at: top)
        try send(.leftMouseDragged, at: edge)
        for _ in 0..<35 where abs(previous.y - clip.bounds.minY) < 70 {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertGreaterThan(abs(previous.y - clip.bounds.minY), 60)
        try send(.leftMouseUp, at: edge)
        let movedIndex = try XCTUnwrap(library.items.firstIndex(of: head))
        XCTAssertGreaterThanOrEqual(movedIndex, Int(visible.height / 60))
        XCTAssertEqual(board.changeCount, stamp)
    }
}
