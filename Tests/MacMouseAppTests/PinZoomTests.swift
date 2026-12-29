import AppKit
import XCTest
@testable import MacMouseApp

final class PinZoomTests: XCTestCase {
    private let screen = CGRect(x: -1440, y: 40, width: 1440, height: 900)
    private let center = CGPoint(x: -720, y: 490)

    @MainActor
    func testOnlyTopmostVisibleImageCanReceiveZoom() {
        let lower = UUID(), upper = UUID(), hidden = UUID()
        let windows = [lower: (11, CGRect(x: 0, y: 10, width: 240, height: 200)),
                       upper: (12, CGRect(x: 60, y: 60, width: 210, height: 200))]
        let overlap = CGPoint(x: 120, y: 120)
        for ids in [[lower, hidden, upper], [upper, lower, hidden]] {
            func target(_ number: Int, at point: CGPoint) -> UUID? {
                ScreenshotPins.frontmostImage(at: point, window: number, ids: ids) { windows[$0] }
            }
            XCTAssertEqual(target(12, at: overlap), upper)
            XCTAssertEqual(target(11, at: overlap), lower)
            XCTAssertNil(target(20, at: overlap), "Another app or toolbar covers both pins")
            XCTAssertNil(target(12, at: CGPoint(x: 20, y: 20)))
            XCTAssertNil(target(11, at: CGPoint(x: 300, y: 300)))
        }
    }

    @MainActor
    func testContextMenuKeepsOriginalTargetAndDoesNotBindKeys() {
        _ = NSApplication.shared
        let layout = PinImageLayout(pixels: CGSize(width: 400, height: 240), visibleFrame: screen, backingScale: 1)
        let original = layout.frame(at: center, scale: layout.initialScale)
        var frames = [original, original]
        var hovered = 1
        let menu = PinZoomMenu { [index = hovered] command in
            frames[index] = layout.zoom(command, from: frames[index], at: self.center)
        }
        XCTAssertEqual(menu.items.map(\.title), ["放大", "缩小", "恢复原始大小"])
        XCTAssertTrue(menu.items.allSatisfy { $0.keyEquivalent.isEmpty })
        hovered = 0
        menu.performActionForItem(at: 0)
        XCTAssertEqual(frames[1].width, 500)
        menu.performActionForItem(at: 1)
        XCTAssertEqual(frames[1], original)
        menu.performActionForItem(at: 1)
        XCTAssertEqual(frames[1].width, 320)
        XCTAssertEqual(frames[hovered], original)
        menu.performActionForItem(at: 2)
        XCTAssertEqual(frames, [original, original])
    }

    func testWheelAndPinchZoomKeepTheHoveredPointWithinTheImage() {
        let layout = PinImageLayout(pixels: CGSize(width: 600, height: 400), visibleFrame: screen, backingScale: 2)
        let original = layout.frame(at: center, scale: layout.initialScale)
        let point = CGPoint(x: original.maxX - 0.1, y: original.minY + 0.1)
        var frame = original
        for _ in 0..<20 {
            frame = layout.zoom(.magnify(0.82), from: frame, at: point)
            XCTAssertTrue(frame.contains(point))
        }
        XCTAssertLessThan(frame.width, original.width)
        XCTAssertGreaterThan(layout.zoom(.magnify(1.2), from: frame, at: point).width, frame.width)
        XCTAssertEqual(layout.zoom(.magnify(-1), from: frame, at: point), frame)
        XCTAssertEqual(layout.zoom(.magnify(.nan), from: frame, at: point), frame)
    }

    func testMenuZoomAndResetUseTheCurrentDisplayScale() {
        for backingScale: CGFloat in [1, 2] {
            let layout = PinImageLayout(pixels: CGSize(width: 640, height: 320),
                                        visibleFrame: screen, backingScale: backingScale)
            let initial = layout.frame(at: center, scale: layout.initialScale)
            XCTAssertEqual(initial.width, 640 / backingScale)
            let enlarged = layout.zoom(.zoomIn, from: initial, at: center)
            XCTAssertEqual(enlarged.width, initial.width * 1.25)
            XCTAssertEqual(enlarged.height, initial.height * 1.25)
            XCTAssertEqual(layout.zoom(.zoomOut, from: enlarged, at: center), initial)
            let reduced = layout.zoom(.zoomOut, from: initial, at: center)
            XCTAssertLessThan(reduced.width, initial.width)
            XCTAssertEqual(layout.zoom(.reset, from: reduced, at: center), initial)
            XCTAssertEqual(layout.zoom(.reset, from: enlarged, at: center), initial)
        }
    }

    func testActualSizeIsIndependentOfOpeningFitAndAllowsSmallPinsToShrink() {
        let large = PinImageLayout(pixels: CGSize(width: 2400, height: 1200), visibleFrame: screen, backingScale: 2)
        let fitted = large.frame(at: center, scale: large.initialScale)
        XCTAssertEqual(fitted.width, 936)
        let actual = large.zoom(.reset, from: fitted, at: center)
        XCTAssertEqual(actual.size, CGSize(width: 1200, height: 600))

        let odd = PinImageLayout(pixels: CGSize(width: 641, height: 321), visibleFrame: screen, backingScale: 2)
        let oddReset = odd.zoom(.reset, from: fitted, at: center)
        XCTAssertEqual(oddReset.size, CGSize(width: 320.5, height: 160.5))
        XCTAssertEqual(oddReset.minX * 2, (oddReset.minX * 2).rounded())

        let small = PinImageLayout(pixels: CGSize(width: 64, height: 32), visibleFrame: screen, backingScale: 2)
        let opened = small.frame(at: center, scale: small.initialScale)
        XCTAssertEqual(opened.width, 100)
        let reset = small.zoom(.reset, from: opened, at: center)
        XCTAssertEqual(reset.size, CGSize(width: 32, height: 16))
        XCTAssertLessThan(small.zoom(.zoomOut, from: reset, at: center).width, reset.width)
        let tiny = PinImageLayout(pixels: CGSize(width: 1, height: 1), visibleFrame: screen, backingScale: 2)
        let one = tiny.zoom(.reset, from: opened, at: center)
        XCTAssertEqual(one.size, CGSize(width: 1, height: 1))
        XCTAssertEqual(tiny.zoom(.zoomIn, from: one, at: center).width, 2)
    }

    func testRepeatedZoomRemainsOnTargetAtEdgesAndFitsLargeImages() {
        let layout = PinImageLayout(pixels: CGSize(width: 6800, height: 3900), visibleFrame: screen, backingScale: 2)
        let original = layout.frame(at: center, scale: layout.initialScale)
        XCTAssertEqual(original.width, 936)
        let bounds = screen.insetBy(dx: 8, dy: 8)
        for point in [CGPoint(x: original.minX + 0.8, y: original.minY + 0.8),
                      CGPoint(x: original.maxX - 0.1, y: original.maxY - 0.1)] {
            var frame = original
            for command in [PinZoomCommand.zoomOut, .zoomIn] {
                for _ in 0..<30 {
                    frame = layout.zoom(command, from: frame, at: point)
                    XCTAssertTrue(bounds.contains(frame))
                    XCTAssertTrue(frame.contains(point))
                    XCTAssertGreaterThanOrEqual(frame.width, 100)
                    XCTAssertLessThanOrEqual(frame.height, bounds.height - 116)
                }
                XCTAssertEqual(layout.zoom(command, from: frame, at: point), frame)
            }
            let reset = layout.zoom(.reset, from: frame, at: point)
            XCTAssertEqual(reset.height, bounds.height - 116)
            XCTAssertGreaterThan(reset.width, original.width)
            XCTAssertTrue(bounds.contains(reset))
            XCTAssertTrue(reset.contains(point))
        }
    }

    @MainActor
    func testPinsCreatedDuringSelectionStayHiddenWhenRecordingStarts() throws {
        _ = NSApplication.shared
        let suite = "mouseaim.pin-zoom.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let support = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let board = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: board)
        let archive = CaptureArchive(support: support, defaults: defaults)
        let pins = ScreenshotPins(archive: archive, history: history)
        defer {
            pins.shutdown()
            history.shutdown()
            board.releaseGlobally()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: support)
        }
        let context = try XCTUnwrap(CGContext(data: nil, width: 128, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let first = UUID(), draft = UUID()
        XCTAssertTrue(pins.beginSelection().isEmpty)
        pins.pin(image, id: first, at: .zero)
        pins.pin(image, id: first, at: .zero)
        let existing = try XCTUnwrap(pins.editor(for: first))
        XCTAssertTrue(existing.windowIDs.isEmpty)
        XCTAssertFalse(existing.isEditing)
        pins.pin(image, id: draft, at: .zero, draft: true)
        let editor = try XCTUnwrap(pins.editor(for: draft))
        XCTAssertTrue(editor.windowIDs.isEmpty)
        XCTAssertTrue(editor.isEditing)
        XCTAssertFalse(existing.zoom(.zoomIn, at: .zero))
        pins.recordingChanged(true)
        pins.endSelection()
        XCTAssertTrue(existing.windowIDs.isEmpty)
        XCTAssertTrue(editor.windowIDs.isEmpty)
        XCTAssertFalse(editor.zoom(.reset, at: .zero))
    }

    func testVeryNarrowImageZoomUsesLongEdge() {
        let layout = PinImageLayout(pixels: CGSize(width: 1, height: 480), visibleFrame: screen, backingScale: 2)
        let original = layout.frame(at: center, scale: layout.initialScale)
        let point = CGPoint(x: original.midX, y: original.midY)
        let smaller = layout.zoom(.zoomOut, from: original, at: point)
        XCTAssertEqual(smaller.width, 1)
        XCTAssertEqual(smaller.height, 192)
        XCTAssertTrue(smaller.contains(point))
        XCTAssertEqual(layout.scale(for: smaller.size), 0.4)
    }
}
