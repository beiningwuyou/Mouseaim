import AppKit
import XCTest
@testable import MacMouseApp

final class PinEditorTests: XCTestCase {
    private func fixture(width: Int = 80, height: Int = 50) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let p = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                p[offset] = UInt8(x % 256)
                p[offset + 1] = UInt8(y % 256)
                p[offset + 2] = 172
                p[offset + 3] = 255
            }
        }
        return try XCTUnwrap(context.makeImage())
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        let data = try XCTUnwrap(image.dataProvider?.data)
        let bytes = try XCTUnwrap(CFDataGetBytePtr(data))
        let offset = y * image.bytesPerRow + x * 4
        return Array(UnsafeBufferPointer(start: bytes + offset, count: 4))
    }

    func testOpaqueMaskClipsAndCoversAllTouchedPixelsIncludingFractionalEdges() throws {
        let original = try fixture()
        var doc = PinEditorDocument(image: original)
        XCTAssertTrue(doc.apply(.mask, from: CGPoint(x: 21.2, y: 15.1), to: CGPoint(x: -3, y: 3.9)))
        XCTAssertEqual(try pixel(doc.image, 0, 3), [0, 0, 0, 255])
        XCTAssertEqual(try pixel(doc.image, 21, 15), [0, 0, 0, 255])
        XCTAssertEqual(try pixel(doc.image, 22, 15), [22, 15, 172, 255])
        XCTAssertEqual(try pixel(doc.image, 21, 35), [21, 35, 172, 255])
        XCTAssertEqual(try pixel(original, 21, 15), [21, 15, 172, 255])
    }

    func testCropThenMaskUndoRedoKeepsTopLeftCoordinatesAndRealPixels() throws {
        var doc = try PinEditorDocument(image: fixture())
        XCTAssertTrue(doc.apply(.crop, from: CGPoint(x: 35, y: 18), to: CGPoint(x: 15, y: 8)))
        XCTAssertEqual(doc.image.width, 20)
        XCTAssertEqual(doc.image.height, 10)
        XCTAssertEqual(try pixel(doc.image, 0, 0), [15, 8, 172, 255])
        XCTAssertEqual(try pixel(doc.image, 19, 9), [34, 17, 172, 255])
        XCTAssertEqual(CFDataGetLength(try XCTUnwrap(doc.image.dataProvider?.data)), doc.image.bytesPerRow * 10)
        XCTAssertTrue(doc.apply(.mask, from: .zero, to: CGPoint(x: 9, y: 4)))
        XCTAssertEqual(try pixel(doc.image, 4, 3), [0, 0, 0, 255])
        XCTAssertTrue(doc.undo())
        XCTAssertEqual(try pixel(doc.image, 4, 3), [19, 11, 172, 255])
        XCTAssertTrue(doc.undo())
        XCTAssertEqual(doc.image.width, 80)
        XCTAssertFalse(doc.canUndo)
        XCTAssertTrue(doc.redo())
        XCTAssertTrue(doc.redo())
        XCTAssertEqual(try pixel(doc.image, 4, 3), [0, 0, 0, 255])
        XCTAssertFalse(doc.canRedo)
    }

    func testMosaicSamplesTheSelectedRegionAndPreservesSurroundings() throws {
        var doc = try PinEditorDocument(image: fixture())
        XCTAssertTrue(doc.apply(.mosaic, from: CGPoint(x: 6, y: 3), to: CGPoint(x: 36, y: 13)))
        XCTAssertEqual(try pixel(doc.image, 6, 3), try pixel(doc.image, 15, 12))
        XCTAssertNotEqual(try pixel(doc.image, 6, 3), try pixel(doc.image, 16, 3))
        XCTAssertLessThan(try pixel(doc.image, 6, 3)[1], 13)
        XCTAssertEqual(try pixel(doc.image, 6, 13), [6, 13, 172, 255])
        XCTAssertEqual(try pixel(doc.image, 6, 38), [6, 38, 172, 255])
    }

    func testArrowAndRectangleAreFlattenedAndNewEditsDiscardRedo() throws {
        var doc = try PinEditorDocument(image: fixture())
        XCTAssertTrue(doc.apply(.arrow, from: CGPoint(x: 8, y: 12), to: CGPoint(x: 55, y: 12)))
        XCTAssertEqual(try pixel(doc.image, 26, 12)[0], 255)
        XCTAssertTrue(doc.undo())
        XCTAssertTrue(doc.apply(.rectangle, from: CGPoint(x: 7, y: 5), to: CGPoint(x: 55, y: 17)))
        XCTAssertFalse(doc.redo())
        XCTAssertEqual(try pixel(doc.image, 26, 5)[0], 255)
        XCTAssertEqual(try pixel(doc.image, 26, 12), [26, 12, 172, 255])
    }

    func testInvalidSelectionLeavesCurrentRasterUntouched() throws {
        var doc = try PinEditorDocument(image: fixture())
        XCTAssertFalse(doc.apply(.crop, from: .zero, to: CGPoint(x: 10, y: 0)))
        XCTAssertFalse(doc.apply(.mask, from: .zero, to: CGPoint(x: CGFloat.nan, y: 1)))
        XCTAssertFalse(doc.apply(.mosaic, from: .zero, to: CGPoint(x: -2, y: -5)))
        XCTAssertFalse(doc.undo())
        XCTAssertEqual(try pixel(doc.image, 0, 0), [0, 0, 172, 255])
    }

    @MainActor
    func testControllerNotifiesOnlyForCompletedEditsWithoutOpeningOrCopying() async throws {
        _ = NSApplication.shared
        var changes: [CGImage] = []
        let controller = try PinnedImageController(image: fixture(), onChange: { changes.append($0) },
                                                  onCopy: { XCTFail() }, onShare: { _ in XCTFail() },
                                                  onSelect: { XCTFail() }, onClose: { XCTFail() })
        controller.onDone = { XCTFail() }
        controller.apply(.mask, from: .zero, to: CGPoint(x: 40, y: 9))
        controller.apply(.crop, from: .zero, to: .zero)
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(try pixel(XCTUnwrap(changes.first), 2, 2), [0, 0, 0, 255])
        XCTAssertTrue(controller.windowIDs.isEmpty)
        XCTAssertFalse(controller.contains(.zero))
        controller.close()
    }

    @MainActor
    func testExplicitDoneIsDifferentFromLosingFocusOrReturningToOverview() async throws {
        _ = NSApplication.shared
        var events: [String] = []
        let controller = try PinnedImageController(
            image: fixture(), onChange: { _ in events.append("change") }, onCopy: { events.append("copy") },
            onShare: { _ in XCTFail() }, onSelect: { events.append("select") }, onClose: { events.append("close") }
        )
        controller.onBeginEditing = { events.append("begin") }
        controller.onFinishEditing = { events.append("finish") }
        controller.onDone = { events.append("done") }
        controller.edit()
        controller.apply(.mask, from: .zero, to: CGPoint(x: 40, y: 9))
        controller.perform(.undo)
        XCTAssertEqual(try pixel(controller.image, 2, 2), [2, 2, 172, 255])
        controller.perform(.redo)
        XCTAssertEqual(try pixel(controller.image, 2, 2), [0, 0, 0, 255])
        controller.finishEditing()
        XCTAssertEqual(events, ["begin", "change", "change", "change", "finish"])
        events.removeAll()
        controller.edit()
        controller.perform(.done)
        controller.perform(.done)
        controller.perform(.select)
        controller.perform(.close)
        controller.close()
        XCTAssertEqual(events, ["begin", "done", "finish", "select", "close"])
    }

    func testFreehandRetainsIntermediatePointsAndUndoesOneStrokeAtATime() throws {
        var doc = try PinEditorDocument(image: fixture())
        let start = CGPoint(x: 8, y: 8)
        let end = CGPoint(x: 58, y: 8)
        let path = [start, CGPoint(x: 8, y: 35), CGPoint(x: 58, y: 35), end]
        let stroke = PinEdit(.pen, from: start, to: end, image: doc.image, points: path)
        XCTAssertTrue(doc.apply(stroke))
        XCTAssertEqual(try pixel(doc.image, 28, 35)[0], 255)
        XCTAssertEqual(try pixel(doc.image, 28, 8), [28, 8, 172, 255])
        XCTAssertTrue(doc.undo())
        XCTAssertEqual(try pixel(doc.image, 28, 35), [28, 35, 172, 255])
        XCTAssertFalse(doc.canUndo)
        XCTAssertTrue(doc.redo())
        XCTAssertEqual(try pixel(doc.image, 28, 35)[0], 255)
    }

    func testTextFlattensAtTheRequestedCornerAndSurvivesUndoAndRedo() throws {
        var doc = try PinEditorDocument(image: fixture(width: 160, height: 90))
        let at = CGPoint(x: 159, y: 89)
        XCTAssertNil(PinEdit(.text, from: at, to: at, image: doc.image, text: "  "))
        XCTAssertTrue(doc.apply(PinEdit(.text, from: at, to: at, image: doc.image, text: "日期")))
        let marked = try XCTUnwrap(doc.image.dataProvider?.data) as Data
        func changedPixels(_ data: Data, _ image: CGImage, y: Range<Int>) -> Int {
            var count = 0
            for row in y {
                for x in 0..<image.width where data[row * image.bytesPerRow + 4 * x] > 200 {
                    count += 1
                }
            }
            return count
        }
        XCTAssertGreaterThan(changedPixels(marked, doc.image, y: 55..<90), 20)
        XCTAssertEqual(changedPixels(marked, doc.image, y: 0..<55), 0)
        XCTAssertTrue(doc.undo())
        XCTAssertEqual(changedPixels(try XCTUnwrap(doc.image.dataProvider?.data) as Data, doc.image, y: 0..<90), 0)
        XCTAssertTrue(doc.redo())
        XCTAssertEqual(try XCTUnwrap(doc.image.dataProvider?.data) as Data, marked)
    }
}
