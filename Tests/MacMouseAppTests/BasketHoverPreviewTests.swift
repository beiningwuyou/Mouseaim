import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

/// A decoder can finish after cancellation. Hold its result until the test has
/// already moved to a different tile or closed the basket.
@MainActor
private final class HeldBasketPreview {
    private var pending: CheckedContinuation<Void, Never>?
    private var released = false
    var started: Bool { pending != nil }
    private(set) var finished = false

    func load() async -> BasketPreviewContent {
        if !released { await withCheckedContinuation { pending = $0 } }
        finished = true
        return .file("A")
    }

    func release() {
        released = true
        pending?.resume()
        pending = nil
    }
}

final class BasketHoverPreviewTests: XCTestCase {
    @MainActor
    func testPassivePreviewWindowStaysBesideSourceAndDismissesOnMouseExit() async throws {
        _ = NSApplication.shared
        let url = URL(fileURLWithPath: #filePath)
        let board = NSPasteboard.withUniqueName()
        let basket = FileBasketController(previewURLs: [url], pasteboard: board, showWindows: false)
        let stamp = board.changeCount
        let item = try XCTUnwrap(basket.contents.items.first)
        let parent = BasketPanel(contentRect: CGRect(origin: .zero, size: basket.panelSize),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        parent.ignoresMouseEvents = true
        parent.isReleasedWhenClosed = false
        parent.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        let source = BasketDragSource()
        source.basket = basket
        source.item = item
        parent.contentView = source
        parent.center()
        parent.orderBack(nil)
        defer {
            basket.shutdown()
            parent.orderOut(nil)
            parent.contentView = nil
            board.releaseGlobally()
        }
        source.updateTrackingAreas()
        XCTAssertTrue(source.trackingAreas.contains { $0.options.contains([.activeAlways, .inVisibleRect, .mouseEnteredAndExited]) })
        let point = CGPoint(x: parent.frame.midX, y: parent.frame.midY)
        let preview = basket.hoverPreview
        preview.schedule(for: item, load: { .text("第一段\n\n第二段", truncated: false) },
            present: { preview.show($0, title: "文字摘录", from: source, at: point) })
        try await waitUntil { parent.childWindows?.first?.isVisible == true }
        let shown = try XCTUnwrap(parent.childWindows?.first)
        XCTAssertTrue(shown.ignoresMouseEvents)
        XCTAssertFalse(shown.canBecomeKey || shown.canBecomeMain || shown.isKeyWindow)
        XCTAssertFalse(shown.frame.contains(point))
        XCTAssertGreaterThan(shown.frame.width, 300)
        XCTAssertGreaterThan(shown.frame.height, 55)
        let exit = try XCTUnwrap(NSEvent.enterExitEvent(with: .mouseExited, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: parent.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
        source.mouseExited(with: exit)
        XCTAssertFalse(shown.isVisible)
        XCTAssertTrue(parent.childWindows?.isEmpty ?? true)
        XCTAssertTrue(basket.selection.isEmpty)
        XCTAssertEqual(board.changeCount, stamp)
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("等待预览任务超时")
    }

    @MainActor
    func testLateResultAndExitFromPreviousTileDoNotReplaceNextPreview() async throws {
        let source = URL(fileURLWithPath: #filePath)
        let items = FileBasket([source, source.deletingLastPathComponent()]).items
        guard items.count == 2 else { return XCTFail("无法创建两条预览项目") }
        let preview = BasketHoverPreview(delay: .zero)
        let slow = HeldBasketPreview()
        defer { slow.release(); preview.dismiss() }
        var shown: [String] = []
        let present: (BasketPreviewContent) -> Void = {
            guard case .file(let label) = $0 else { return XCTFail("预览类型不符") }
            shown.append(label)
        }
        preview.schedule(for: items[0], load: { await slow.load() }, present: present)
        try await waitUntil { slow.started }
        preview.schedule(for: items[1], load: { .file("B") }, present: present)
        preview.dismiss(items[0])
        try await waitUntil { !shown.isEmpty }
        slow.release()
        try await waitUntil { slow.finished }
        await Task.yield()
        XCTAssertEqual(shown, ["B"])
    }

    @MainActor
    func testExitBeforeDelaySkipsDecodingAndDismissDuringLoadSkipsPresentation() async throws {
        let item = try XCTUnwrap(FileBasket([URL(fileURLWithPath: #filePath)]).items.first)
        let preview = BasketHoverPreview(delay: .milliseconds(20))
        let slow = HeldBasketPreview()
        defer { slow.release(); preview.dismiss() }
        preview.schedule(for: item, load: {
            XCTFail("移出后不应开始读取")
            return .unavailable
        }, present: { _ in XCTFail("移出后不应显示预览") })
        preview.dismiss(item)
        try await Task.sleep(for: .milliseconds(60))
        preview.schedule(for: item, load: { await slow.load() },
                         present: { _ in XCTFail("关闭后不应重新弹出预览") })
        try await waitUntil { slow.started }
        preview.dismiss()
        slow.release()
        try await waitUntil { slow.finished }
        await Task.yield()
    }

    @MainActor
    func testPlacementPrefersFreeSideAndStaysOnNegativeOriginDisplay() {
        let screen = CGRect(x: -1440, y: -960, width: 1440, height: 900)
        let size = CGSize(width: 320, height: 280)
        for left in [true, false] {
            let basket = CGRect(x: left ? screen.minX : screen.maxX - 436,
                                y: left ? screen.minY : screen.maxY - 228, width: 436, height: 228)
            let anchor = CGRect(x: basket.midX, y: left ? basket.minY + 12 : basket.maxY - 104,
                                width: 90, height: 92)
            let frame = BasketHoverPreview.frame(size: size, beside: anchor, basket: basket, in: screen)
            XCTAssertEqual(frame.size, size)
            XCTAssertTrue(screen.contains(frame))
            XCTAssertTrue(left ? frame.minX >= basket.maxX : frame.maxX <= basket.minX)
        }
    }

    @MainActor
    func testNarrowScreenUsesSpaceAboveOrBelowBasket() {
        let screen = CGRect(x: -660, y: -930, width: 660, height: 900)
        let size = CGSize(width: 300, height: 260)
        for bottom in [true, false] {
            let basket = CGRect(x: screen.midX - 218, y: bottom ? screen.minY : screen.maxY - 228,
                                width: 436, height: 228)
            let anchor = CGRect(x: basket.minX + 10, y: basket.midY - 46, width: 98, height: 92)
            let frame = BasketHoverPreview.frame(size: size, beside: anchor, basket: basket, in: screen)
            XCTAssertEqual(frame.size, size)
            XCTAssertTrue(screen.contains(frame))
            XCTAssertTrue(bottom ? frame.minY >= basket.maxY : frame.maxY <= basket.minY)
        }
    }
}
