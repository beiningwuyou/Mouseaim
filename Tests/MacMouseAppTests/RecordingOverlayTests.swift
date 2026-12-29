import AppKit
import QuartzCore
import SwiftUI
import XCTest
@testable import MacMouseApp

final class RecordingOverlayTests: XCTestCase {
    @MainActor
    func testBatchOptionsFitOnOneRowWithCaptureAndReviewControls() {
        _ = NSApplication.shared
        let offers = [
            OfferContent(status: "未复制", record: {}, add: {}, pin: {}, batchCount: 30, addBatch: {},
                         close: {}, exited: {}),
            OfferContent(status: "已复制并存档", record: nil, add: {}, batchCount: 2, addBatch: {},
                         close: {}, exited: {}),
            OfferContent(status: "已存档，未复制", record: nil, add: {}, batchCount: 30, addBatch: {},
                         close: {}, exited: {})
        ]
        let single = OfferContent(status: "已复制", record: {}, add: {}, pin: {}, close: {}, exited: {})
        let height = NSHostingView(rootView: single).fittingSize.height
        for offer in offers {
            let size = NSHostingView(rootView: offer).fittingSize
            XCTAssertLessThan(size.width, 620)
            XCTAssertEqual(height, size.height, accuracy: 1)
        }
    }

    @MainActor
    func testCaptureSafetyControlsFitWithoutAnActiveRecording() async throws {
        _ = NSApplication.shared
        let state = RecordingControls()
        state.set(.running, now: ProcessInfo.processInfo.systemUptime - 3660)
        state.lowSpace = true
        let offer = OfferContent(status: "录屏已保存，未复制", record: nil, add: {}, open: {},
                                 gif: {}, copy: {}, close: {}, exited: {})
        let preview = VStack(spacing: 16) {
            RecordingBar(controls: state)
            offer
            PinEditorBar(tool: nil, canUndo: false, canRedo: false, isDraft: true, isSaving: true,
                         action: { _ in }, move: { _ in })
        }.padding(18).background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: preview)
        let size = host.fittingSize
        XCTAssertLessThan(size.width, 640)
        XCTAssertGreaterThan(size.height, 155)
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.contentView = host
        defer { panel.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let bytes = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        if let path = ProcessInfo.processInfo.environment["MOUSEAIM_CAPTURE_PREVIEW"] {
            try bytes.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        }
    }

    @MainActor
    func testMaskMovesExistingLayersWithoutCoveringRecordedPixels() throws {
        _ = NSApplication.shared
        let display = CGRect(x: 0, y: 0, width: 320, height: 180)
        let original = CGRect(x: 20, y: 30, width: 120, height: 80)
        let mask = RecordingMask(size: display.size, area: original)
        let panel = NSPanel(contentRect: display, styleMask: [.nonactivatingPanel, .borderless],
                            backing: .buffered, defer: false)
        panel.contentView = mask
        let surface = try XCTUnwrap(mask.layer)
        let layers = try XCTUnwrap(surface.sublayers)
        let shades = layers.filter { $0.backgroundColor != nil }
        let border = try XCTUnwrap(layers.first { $0.borderWidth > 0 })
        XCTAssertEqual(shades.count, 4)
        XCTAssertEqual(border.borderWidth, 1)
        XCTAssertEqual(try XCTUnwrap(border.borderColor).alpha, 0.82, accuracy: 0.001)

        for area in [original, CGRect(origin: .zero, size: original.size),
                     CGRect(x: 200, y: 100, width: 120, height: 80), original] {
            mask.area = area
            XCTAssertEqual(surface.sublayers?.map(ObjectIdentifier.init), layers.map(ObjectIdentifier.init))
            XCTAssertEqual(border.frame.insetBy(dx: 1, dy: 1), area)
            XCTAssertTrue(layers.allSatisfy { $0.animationKeys()?.isEmpty ?? true })
            var covered = area.width * area.height
            for (index, shade) in shades.enumerated() {
                XCTAssertEqual(try XCTUnwrap(shade.backgroundColor).alpha, 0.34, accuracy: 0.001)
                let frame = shade.frame
                guard !frame.isEmpty else { continue }
                XCTAssertTrue(display.contains(frame))
                XCTAssertTrue(frame.intersection(area).isEmpty)
                for other in shades.prefix(index) {
                    XCTAssertTrue(frame.intersection(other.frame).isEmpty)
                }
                covered += frame.width * frame.height
            }
            XCTAssertEqual(covered, display.width * display.height)
        }
    }

    @MainActor
    func testRepeatedDragSamplesStillEndExactlyOnceAndCancellationResetsPosition() throws {
        _ = NSApplication.shared
        let controls = RecordingControls()
        controls.set(.running)
        let handle = RecordingMoveHandle.Handle(controls: controls)
        let panel = NSPanel(contentRect: CGRect(x: 50, y: 50, width: 40, height: 40),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.contentView = handle
        var deltas: [CGSize] = []
        var endings: [Bool] = []
        controls.beginMove = { true }
        controls.moveBy = { deltas.append($0) }
        controls.endMove = { endings.append($0) }
        func event(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 10),
                                             modifierFlags: [], timestamp: 1, windowNumber: panel.windowNumber,
                                             context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }

        for cancelled in [true, false] {
            handle.mouseDown(with: try event(.leftMouseDown, x: 10))
            let sample = try event(.leftMouseDragged, x: 22)
            for _ in 0..<25 { handle.mouseDragged(with: sample) }
            if cancelled { handle.finish(cancelled: true) }
            handle.mouseUp(with: try event(.leftMouseUp, x: 22))
        }
        XCTAssertEqual(deltas, Array(repeating: CGSize(width: 12, height: 0), count: 2))
        XCTAssertEqual(endings, [true, false])
    }
}
