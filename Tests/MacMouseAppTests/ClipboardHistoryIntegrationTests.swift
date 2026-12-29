import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

final class ClipboardHistoryIntegrationTests: XCTestCase {
    @MainActor
    private func png(width: Int) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 5,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let data = try XCTUnwrap(bitmap.bitmapData)
        memset(data, 255, bitmap.bytesPerRow * bitmap.pixelsHigh)
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    @MainActor
    func testRetinaBasketThumbnailLeavesClipboardPreviewSizeUnchanged() async throws {
        let data = try png(width: 448)
        let target = Int(BasketGrid.thumbnailWidth * 2)
        let basket = await ClipboardThumbnails.shared.thumbnail(data, maxPixelSize: target)
        let history = await ClipboardThumbnails.shared.thumbnail(data)
        XCTAssertEqual(basket?.width, target)
        XCTAssertEqual(history?.width, 80)
    }

    @MainActor
    func testReplacingTextPreservesTheLastEditableScreenshotAndItsHistory() async throws {
        let board = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: board)
        defer { history.shutdown(); board.releaseGlobally() }
        history.setEnabled(true)
        let id = UUID(), source = try png(width: 22), edited = try png(width: 15)
        XCTAssertTrue(history.copyScreenshot(id: id, png: source))
        let paste = try TemporaryTextPaste(pasteboard: board, text: "临时文字")
        history.recordChanges()
        paste.restore()
        XCTAssertEqual(history.imageID(atChange: board.changeCount), id)
        history.updateScreenshot(id: id, png: edited)
        history.recordChanges()
        XCTAssertEqual(history.results.count, 1)
        XCTAssertEqual(history.results.first?.screenshotID, id)
        XCTAssertEqual(board.data(forType: .png), edited)
        XCTAssertEqual(board.availableType(from: [.tiff]), .tiff)
    }

    @MainActor
    func testScreenshotEditsReplaceHistoryAndBothPasteboardRepresentations() async throws {
        let board = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: board)
        defer { history.shutdown(); board.releaseGlobally() }
        history.setEnabled(true)
        let id = UUID(), source = try png(width: 20), edited = try png(width: 12)
        XCTAssertTrue(history.copyScreenshot(id: id, png: source, ifUnchanged: board.changeCount))
        history.recordChanges()
        let stale = try XCTUnwrap(history.results.first)
        history.updateScreenshot(id: id, png: edited)
        history.recordChanges()
        XCTAssertEqual(history.results.count, 1)
        XCTAssertEqual(history.results.first?.screenshotID, id)
        XCTAssertEqual(history.results.first?.date, stale.date)
        XCTAssertNotEqual(history.results.first?.id, stale.id)
        XCTAssertEqual(history.results.first?.content, .image(data: edited, type: "public.png", width: 12, height: 5))
        XCTAssertEqual(board.data(forType: .png), edited)
        let tiff = try XCTUnwrap(board.data(forType: .tiff))
        XCTAssertEqual(NSBitmapImageRep(data: tiff)?.pixelsWide, 12)
        var leaked: ClipboardContent?
        history.onAddToBasket = { leaked = $0.content }
        history.addToBasket(stale)
        history.copy(stale)
        XCTAssertNil(leaked)
        XCTAssertEqual(board.data(forType: .png), edited)
    }

    @MainActor
    func testEditPreservesNewerCopiesIncludingChangesNotYetPolled() async throws {
        let board = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: board)
        defer { history.shutdown(); board.releaseGlobally() }
        history.setEnabled(true)
        let a = UUID(), b = UUID(), source = try png(width: 20), edited = try png(width: 6)
        XCTAssertTrue(history.copyScreenshot(id: a, png: source))
        XCTAssertTrue(history.copyScreenshot(id: b, png: source))
        history.updateScreenshot(id: a, png: edited)
        XCTAssertEqual(board.data(forType: .png), source)
        XCTAssertEqual(history.results.map(\.screenshotID), [b, a])
        let stamp = board.changeCount
        board.clearContents()
        XCTAssertTrue(board.setString("newer", forType: .string))
        history.updateScreenshot(id: b, png: edited)
        XCTAssertFalse(history.copyScreenshot(id: a, png: source, ifUnchanged: stamp))
        XCTAssertEqual(board.string(forType: .string), "newer")
        history.recordChanges()
        XCTAssertEqual(history.results.map(\.screenshotID), [nil, b, a])
        XCTAssertTrue(history.copyScreenshot(id: a, png: edited))
        XCTAssertEqual(history.results.map(\.screenshotID), [a, nil, b])
        XCTAssertEqual(board.data(forType: .png), edited)
        history.copy(try XCTUnwrap(history.results.last))
        history.updateScreenshot(id: b, png: source)
        XCTAssertEqual(history.results.map(\.screenshotID), [b, a, nil])
        XCTAssertEqual(board.data(forType: .png), source)
    }

    @MainActor
    func testPinFromHistoryOrClipboardSharesIdentityAndUpdatesExternalImage() async throws {
        let board = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: board)
        defer { history.shutdown(); board.releaseGlobally() }
        history.setEnabled(true)
        var pins: [UUID] = [], widths: [Int] = []
        history.onPin = { image, id in pins.append(id); widths.append(image.width) }
        let source = try png(width: 24), edited = try png(width: 17)
        board.clearContents()
        XCTAssertTrue(board.setData(source, forType: .png))
        history.recordChanges()
        history.pin(try XCTUnwrap(history.results.first))
        let id = try XCTUnwrap(pins.first)
        history.pinCurrentImage()
        history.updateScreenshot(id: id, png: edited)
        history.pinCurrentImage()
        history.pin(try XCTUnwrap(history.results.first))
        XCTAssertEqual(pins, [id, id, id, id])
        XCTAssertEqual(widths, [24, 24, 17, 17])
        XCTAssertEqual(history.results.map(\.screenshotID), [id])
        XCTAssertEqual(board.data(forType: .png), edited)
        let privateItem = NSPasteboardItem()
        privateItem.setData(source, forType: .png)
        privateItem.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        board.clearContents()
        XCTAssertTrue(board.writeObjects([privateItem]))
        var failures = 0
        history.onFeedback = { _ in failures += 1 }
        history.pinCurrentImage()
        XCTAssertEqual(pins.count, 4)
        XCTAssertEqual(failures, 1)
    }

    @MainActor
    func testPrivateDeletedAndDisabledHistoryDoNotRevealOriginal() async throws {
        let board = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: board)
        defer { history.shutdown(); board.releaseGlobally() }
        history.setEnabled(true)
        let id = UUID(), source = try png(width: 20), edited = try png(width: 6)
        let stamp = board.changeCount
        history.updateScreenshot(id: id, png: source)
        XCTAssertTrue(history.results.isEmpty)
        XCTAssertEqual(board.changeCount, stamp)
        XCTAssertTrue(history.copyScreenshot(id: id, png: edited))
        history.clear()
        history.updateScreenshot(id: id, png: try png(width: 3))
        XCTAssertTrue(history.results.isEmpty)
        XCTAssertNotEqual(board.data(forType: .png), source)
        history.setEnabled(false)
        XCTAssertTrue(history.copyScreenshot(id: id, png: source))
        history.updateScreenshot(id: id, png: edited)
        history.setEnabled(true)
        history.recordChanges()
        XCTAssertEqual(board.data(forType: .png), edited)
        XCTAssertTrue(history.results.isEmpty)
    }

    @MainActor
    func testOnlyEligibleNewTextIsArchivedAndRecordingRemainsFileReference() async throws {
        let board = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: board)
        defer { history.shutdown(); board.releaseGlobally() }
        var texts: [String] = []
        history.onArchiveText = { texts.append($0) }
        board.clearContents()
        XCTAssertTrue(board.setString("before", forType: .string))
        history.setEnabled(true)
        history.recordChanges()
        for type in ["org.nspasteboard.TransientType", "org.nspasteboard.ConcealedType", nil, nil] {
            let item = NSPasteboardItem()
            item.setString(type == nil ? "public" : "ignored", forType: .string)
            if let type { item.setData(Data(), forType: .init(type)) }
            board.clearContents()
            XCTAssertTrue(board.writeObjects([item]))
            history.recordChanges()
        }
        history.copy(try XCTUnwrap(history.results.first))
        history.recordChanges()
        let url = URL(fileURLWithPath: "/tmp/Recording.mp4")
        board.clearContents()
        XCTAssertTrue(board.writeObjects([url as NSURL]))
        history.recordRecording(url, copied: true)
        history.recordChanges()
        XCTAssertEqual(history.results.map(\.content), [.files([url]), .text("public")])
        board.clearContents()
        history.copy(try XCTUnwrap(history.results.first))
        XCTAssertEqual(ClipboardHistory.readContent(from: board), .files([url]))
        XCTAssertEqual(texts, ["public"])
    }
}
