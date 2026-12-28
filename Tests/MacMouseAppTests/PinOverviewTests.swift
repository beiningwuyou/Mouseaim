import AppKit
import XCTest
@testable import MacMouseApp

final class PinOverviewTests: XCTestCase {
    func testOrderedSelectionAndDragGrouping() {
        let ids = (0..<10).map { _ in UUID() }
        var state = PinOverviewSelection(ids: ids, selection: [ids[4], UUID(), ids[4], ids[1]])
        XCTAssertEqual(state.chosen, [ids[4], ids[1]])
        XCTAssertEqual(state.dragGroup(for: ids[1]), [ids[4], ids[1]])
        XCTAssertTrue(state.dragGroup(for: ids[0]).isEmpty)
        state.toggle(ids[4])
        state.toggle(ids[3])
        XCTAssertEqual(state.chosen, [ids[1], ids[3]])
        state.toggleAll()
        let expected = [ids[1], ids[3]] + ids.filter { $0 != ids[1] && $0 != ids[3] }
        XCTAssertEqual(state.dragGroup(for: ids[9]), expected)
        state.toggleAll()
        XCTAssertEqual(state.chosen, [])
        XCTAssertEqual(PinOverviewSelection(ids: ids, selection: nil).dragGroup(for: ids[2]), [ids[2]])
    }

    func testTenTilesFitWithoutOverlapAndLongListsScroll() {
        let screen = CGSize(width: 1024, height: 600)
        let layout = PinOverviewLayout(count: 10, available: screen)
        XCTAssertLessThan(layout.panelSize.width, screen.width)
        XCTAssertLessThan(layout.panelSize.height, screen.height)
        let frames = (0..<10).map { layout.frame(for: $0) }
        for (index, frame) in frames.enumerated() {
            XCTAssertTrue(CGRect(origin: .zero, size: layout.documentSize).contains(frame))
            XCTAssertEqual(layout.index(at: CGPoint(x: frame.midX, y: frame.midY), count: 10), index)
            XCTAssertNil(layout.index(at: CGPoint(x: frame.minX - 4, y: frame.midY), count: 10))
            for other in frames.dropFirst(index + 1) { XCTAssertFalse(frame.intersects(other)) }
        }
        let scrolling = PinOverviewLayout(count: 41, available: CGSize(width: 560, height: 400))
        XCTAssertLessThanOrEqual(scrolling.panelSize.height, 400)
        XCTAssertGreaterThan(scrolling.documentSize.height, scrolling.panelSize.height)
        let last = scrolling.frame(for: 40)
        XCTAssertEqual(scrolling.index(at: CGPoint(x: last.midX, y: last.midY), count: 41), 40)
    }

    func testSmallOverviewsFitTheirContentAndRetainBothToolbars() {
        let screen = CGSize(width: 1280, height: 800)
        let full = PinOverviewLayout(count: 4, available: screen)
        for count in [1, 2] {
            let compact = PinOverviewLayout(count: count, available: screen)
            XCTAssertLessThan(compact.panelSize.width, full.panelSize.width)
            XCTAssertLessThan(compact.panelSize.height, full.panelSize.height)
            XCTAssertGreaterThanOrEqual(compact.panelSize.width, 320)
            XCTAssertEqual(compact.panelSize.height, compact.documentSize.height + 2 * (PinOverviewLayout.toolbarHeight + 1))
            let last = compact.frame(for: count - 1)
            XCTAssertEqual(compact.index(at: CGPoint(x: last.midX, y: last.midY), count: count), count - 1)
            XCTAssertNil(compact.index(at: CGPoint(x: last.minX - 4, y: last.midY), count: count))
        }
    }

    func testGridKeepsHitAreasInsideTheViewportAcrossPanelSizes() {
        for screen in [CGSize(width: 380, height: 280), CGSize(width: 768, height: 450),
                       CGSize(width: 1600, height: 1000)] {
            for count in [1, 2, 3, 4, 9, 10, 17, 47] {
                let layout = PinOverviewLayout(count: count, available: screen)
                XCTAssertLessThanOrEqual(layout.panelSize.width, screen.width)
                XCTAssertLessThanOrEqual(layout.panelSize.height, screen.height)
                let document = CGRect(origin: .zero, size: layout.documentSize)
                let viewportHeight = layout.panelSize.height - 2 * (PinOverviewLayout.toolbarHeight + 1)
                XCTAssertGreaterThan(viewportHeight, 0)
                XCTAssertLessThanOrEqual(viewportHeight, layout.documentSize.height)
                for index in 0..<count {
                    let tile = layout.frame(for: index)
                    XCTAssertTrue(document.contains(tile))
                    XCTAssertGreaterThan(tile.width, 90)
                    XCTAssertEqual(layout.index(at: CGPoint(x: tile.maxX - 2, y: tile.maxY - 2),
                                                count: count), index)
                    XCTAssertNil(layout.index(at: CGPoint(x: tile.maxX + 2, y: tile.midY), count: count))
                }
            }
        }
    }

    @MainActor
    private func makeItems(_ count: Int) throws -> [PinOverviewController.Item] {
        let context = try XCTUnwrap(CGContext(data: nil, width: 80, height: 45, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        return (0..<count).map { _ in PinOverviewController.Item(id: UUID(), image: image) }
    }

    @MainActor
    func testMarqueeRecalculatesFromOriginalOrderAndEditKeepsSelection() async throws {
        let items = try makeItems(10)
        let ids = items.map(\.id)
        var edited: UUID?
        let overview = PinOverviewController(onEdit: { edited = $0 }, onExport: { _ in nil },
                                             onDismiss: { XCTFail("Programmatic hide must not notify dismissal.") })
        overview.prepare(items: items, selection: nil)
        overview.click(ids[7])
        XCTAssertEqual(edited, ids[7])
        XCTAssertNil(overview.selection)
        overview.switchMode()
        overview.click(ids[8])
        let origin = overview.order
        let layout = PinOverviewLayout(count: items.count, available: CGSize(width: 1100, height: 800))
        let frame = layout.frame(for: 0)
        let drag = frame.union(layout.frame(for: 6))
        overview.updateMarquee(drag, origin: origin, layout: layout)
        XCTAssertEqual(overview.selection, [ids[8], ids[0], ids[1], ids[5], ids[6]])
        overview.updateMarquee(frame, origin: origin, layout: layout)
        XCTAssertEqual(overview.selection, [ids[8], ids[0]])
        overview.updateMarquee(nil, origin: origin, layout: layout)
        XCTAssertNil(overview.marquee)
        overview.edit(ids[0])
        XCTAssertEqual(edited, ids[0])
        overview.hide()
        XCTAssertEqual(overview.selection, [ids[8], ids[0]])
        XCTAssertFalse(overview.contains(.zero))
        overview.prepare(items: items.reversed(), selection: overview.selection)
        XCTAssertEqual(overview.selection, [ids[8], ids[0]])
    }

    @MainActor
    func testDragUsesOneFileWriterPerPinInChosenOrderAndRejectsPartialResults() async throws {
        let items = try makeItems(10)
        let ids = items.reversed().map(\.id)
        let files = ids.map { URL(fileURLWithPath: "/tmp/\($0.uuidString).png") }
        var output: [URL]? = files
        var exported: [UUID] = []
        let overview = PinOverviewController(onEdit: { _ in }, onExport: { group in
            exported = group
            return output
        }, onDismiss: {})
        overview.prepare(items: items, selection: ids)
        let source = PinOverviewDragSource()
        source.overview = overview
        let drags = try XCTUnwrap(source.draggingItems(for: ids, at: .zero))
        XCTAssertEqual(drags.count, 10)
        XCTAssertEqual(exported, ids)
        XCTAssertEqual(drags.compactMap { $0.item as? URL }, files)
        output = Array(files.dropLast())
        XCTAssertNil(source.draggingItems(for: ids, at: .zero))
        XCTAssertTrue(overview.exportFailed)
        output = Array(repeating: files[0], count: 10)
        XCTAssertNil(source.draggingItems(for: ids, at: .zero))
        output = nil
        XCTAssertNil(source.draggingItems(for: ids, at: .zero))
        overview.hide()
        output = files
        XCTAssertNil(source.draggingItems(for: ids, at: .zero))
    }
}
