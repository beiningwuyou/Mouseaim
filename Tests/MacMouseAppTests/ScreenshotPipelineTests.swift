import AppKit
import AVFoundation
import ImageIO
import XCTest
import MacMouseCore
@testable import MacMouseApp

@MainActor
private final class CaptureFixture {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let suite = "local.macmouse.capture-test.\(UUID())"
    let board = NSPasteboard.withUniqueName()
    let history: ClipboardHistory
    let defaults: UserDefaults
    let archive: CaptureArchive
    let pins: ScreenshotPins
    var support: URL { root.appendingPathComponent("support", isDirectory: true) }
    var location: URL { root.appendingPathComponent("archive", isDirectory: true) }

    init() throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        archive = CaptureArchive(support: root.appendingPathComponent("support", isDirectory: true), defaults: defaults)
        history = ClipboardHistory(pasteboard: board)
        pins = ScreenshotPins(archive: archive, history: history, showWindows: false)
        archive.setRoot(location)
        archive.behavior = .offer
        archive.beforeEnablingText = { [weak history] in history?.recordChanges() }
        history.onArchiveText = { [weak archive] in archive?.saveText($0) }
        history.onPin = { [weak pins] image, id in pins?.pin(image, id: id, at: .zero) }
        history.setEnabled(true)
    }

    func end() {
        pins.shutdown()
        history.shutdown()
        archive.flush()
        board.releaseGlobally()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    func files(_ folder: CaptureArchive.Folder) throws -> [URL] {
        archive.flush()
        return try FileManager.default.contentsOfDirectory(at: archive.directory(folder), includingPropertiesForKeys: nil)
    }

    func png(gray: CGFloat = 1) throws -> Data {
        let g = try XCTUnwrap(CGContext(data: nil, width: 144, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        g.setFillColor(gray: gray, alpha: 1)
        g.fill(CGRect(x: 0, y: 0, width: 144, height: 80))
        return try RegionCapture.encodePNG(XCTUnwrap(g.makeImage()))
    }

    func shoot(_ png: Data) throws -> UUID {
        let delivery = pins.receive(png: png, at: .zero, stamp: board.changeCount)
        XCTAssertTrue(delivery.copied)
        delivery.pin?()
        return try XCTUnwrap(history.results.first?.screenshotID)
    }
}

/// The upper row is red, green, blue. The lower row is yellow. Vary the
/// brightness so ScreenCaptureKit keeps producing frames even during a drag.
private final class RecordingTiles: NSView {
    private var bright = true

    override func draw(_ dirtyRect: NSRect) {
        let value: CGFloat = bright ? 1 : 0.8
        NSColor(srgbRed: value, green: value, blue: 0, alpha: 1).setFill()
        bounds.fill()
        let colors = [NSColor(srgbRed: value, green: 0, blue: 0, alpha: 1),
                      NSColor(srgbRed: 0, green: value, blue: 0, alpha: 1),
                      NSColor(srgbRed: 0, green: 0, blue: value, alpha: 1)]
        for (index, color) in colors.enumerated() {
            color.setFill()
            CGRect(x: CGFloat(index) * 96, y: 96, width: 96, height: 96).fill()
        }
    }

    func animateForOneSecond() async throws {
        for _ in 0..<10 {
            bright.toggle()
            display()
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

final class ScreenshotPipelineTests: XCTestCase {
    @MainActor
    func testImmediateAndConfirmedGesturesOfferPinBasketAndRecordTheSameArea() throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Region recording requires macOS 15") }
        let f = try CaptureFixture()
        defer { f.end() }
        let capture = RegionCapture(pasteboard: f.board)
        let area = CGRect(x: 20, y: 20, width: 144, height: 80)
        let end = CGPoint(x: area.maxX, y: area.maxY)
        let png = try f.png()
        var recorded: [CGRect] = []
        var collected: [UUID] = []
        capture.onRecord = { recorded.append($0) }
        capture.onAddToBasket = { data, id in
            XCTAssertEqual(data, png)
            if let id { collected.append(id) }
        }
        for immediate in [true, false] {
            let mode = capture.gestureMode(immediate: immediate)
            let point = mode.recordingOffer(at: end)
            XCTAssertEqual(point, end)
            let delivery = f.pins.receive(png: png, at: .zero, stamp: f.board.changeCount)
            XCTAssertTrue(delivery.copied)
            let image = try XCTUnwrap(delivery.image)
            let id = try XCTUnwrap(image.id)
            try XCTUnwrap(capture.basketAction(for: image))()
            XCTAssertEqual(collected.last, id)
            try XCTUnwrap(delivery.pin)()
            XCTAssertNotNil(f.pins.editor(for: id))
            try XCTUnwrap(capture.recordingAction(for: area, at: point))()
            XCTAssertEqual(recorded.last, area)
        }
        XCTAssertEqual(recorded.count, 2)
        XCTAssertEqual(collected.count, 2)
        XCTAssertNil(capture.recordingAction(for: area, at: nil))
        XCTAssertNil(capture.recordingAction(for: CGRect(x: 0, y: 0, width: 15, height: 80), at: end))
        capture.isRecording = true
        XCTAssertNil(capture.recordingAction(for: area, at: end))
    }

    @MainActor
    private func waitForBasketWrites(_ basket: FileBasketController) async throws {
        for _ in 0..<200 where basket.collecting { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(basket.collecting)
    }

    @MainActor
    private func onlyBasketFile(_ basket: FileBasketController) async throws -> URL {
        try await waitForBasketWrites(basket)
        XCTAssertEqual(basket.contents.items.count, 1)
        return try XCTUnwrap(basket.contents.urls.first)
    }

    @MainActor
    func testMaskAfterAddingFromOfferHistoryOrCurrentClipboardReplacesOriginalFileAndPath() async throws {
        enum Source: CaseIterable { case offer, history, clipboard }
        for source in Source.allCases {
            let f = try CaptureFixture()
            let basket = FileBasketController(pasteboard: f.board, showWindows: false)
            let capture = RegionCapture(pasteboard: f.board)
            defer { basket.shutdown(); f.end() }
            AppState.connectBasketSources(basket, pins: f.pins, history: f.history, capture: capture, enabled: true)
            let raw = try f.png()
            let delivery = f.pins.receive(png: raw, at: .zero, stamp: f.board.changeCount)
            let entry = try XCTUnwrap(f.history.results.first)
            let id = try XCTUnwrap(entry.screenshotID)
            switch source {
            case .offer:
                let add = try XCTUnwrap(capture.basketAction(for: XCTUnwrap(delivery.image)))
                add()
            case .history: f.history.addToBasket(entry)
            case .clipboard: basket.addFromClipboard()
            }
            let original = try await onlyBasketFile(basket)
            XCTAssertTrue(basket.hasCollectedImage(id), "\(source)")
            XCTAssertEqual(try Data(contentsOf: original), raw)
            f.history.pin(entry)
            let editor = try XCTUnwrap(f.pins.editor(for: id))
            XCTAssertTrue(editor.apply(.mask, from: .zero, to: CGPoint(x: 80, y: 72)))
            let redacted = try RegionCapture.encodePNG(editor.image)
            XCTAssertNotEqual(raw, redacted)
            f.pins.close(id)
            let updated = try await onlyBasketFile(basket)
            XCTAssertEqual(try Data(contentsOf: updated), redacted, "\(source)")
            XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
            basket.copyPaths()
            XCTAssertEqual(f.board.string(forType: .string), updated.path)
            basket.copyAll()
            XCTAssertEqual(ClipboardHistory.readContent(from: f.board), .files([updated]))
        }
    }

    @MainActor
    func testDisabledBasketRejectsNewOffersButKeepsExistingScreenshotRedacted() async throws {
        let f = try CaptureFixture()
        let basket = FileBasketController(pasteboard: f.board, showWindows: false)
        let capture = RegionCapture(pasteboard: f.board)
        defer { basket.shutdown(); f.end() }
        AppState.connectBasketSources(basket, pins: f.pins, history: f.history, capture: capture, enabled: true)
        let raw = try f.png()
        let id = try f.shoot(raw)
        f.history.addToBasket(try XCTUnwrap(f.history.results.first))
        let original = try await onlyBasketFile(basket)
        let offer = try XCTUnwrap(capture.basketAction(for: .init(png: raw)))

        AppState.connectBasketSources(basket, pins: f.pins, history: f.history, capture: capture, enabled: false)
        offer()
        XCTAssertFalse(basket.collecting)
        XCTAssertEqual(basket.contents.urls, [original])
        let editor = try XCTUnwrap(f.pins.editor(for: id))
        XCTAssertTrue(editor.apply(.mask, from: .zero, to: CGPoint(x: 80, y: 72)))
        let updated = try await onlyBasketFile(basket)
        XCTAssertEqual(try Data(contentsOf: updated), try RegionCapture.encodePNG(editor.image))
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
    }

    @MainActor
    func testRetainedOfferAndStaleHistoryCannotReintroducePixelsAfterClosingPin() async throws {
        let f = try CaptureFixture()
        let basket = FileBasketController(pasteboard: f.board, showWindows: false)
        let capture = RegionCapture(pasteboard: f.board)
        defer { basket.shutdown(); f.end() }
        AppState.connectBasketSources(basket, pins: f.pins, history: f.history, capture: capture, enabled: true)
        let raw = try f.png()
        let delivery = f.pins.receive(png: raw, at: .zero, stamp: f.board.changeCount)
        let add = try XCTUnwrap(capture.basketAction(for: XCTUnwrap(delivery.image)))
        let stale = try XCTUnwrap(f.history.results.first)
        let id = try XCTUnwrap(stale.screenshotID)
        delivery.pin?()
        let editor = try XCTUnwrap(f.pins.editor(for: id))
        XCTAssertTrue(editor.apply(.mask, from: .zero, to: .init(x: 50, y: 50)))
        let redacted = try RegionCapture.encodePNG(editor.image)
        f.pins.close(id)
        f.history.addToBasket(stale)
        XCTAssertFalse(basket.collecting)
        XCTAssertTrue(basket.contents.items.isEmpty)
        add()
        let url = try await onlyBasketFile(basket)
        XCTAssertEqual(try Data(contentsOf: url), redacted)
        let live = try XCTUnwrap(f.history.results.first)
        f.history.addToBasket(live)
        f.history.pin(live)
        f.pins.collect([id], in: basket)
        let latest = try await onlyBasketFile(basket)
        XCTAssertNotEqual(try Data(contentsOf: latest), raw)
        basket.clear()
        f.archive.behavior = .review
        let draft = f.pins.receive(png: raw, at: .zero, stamp: f.board.changeCount)
        XCTAssertNil(draft.image)
        add()
        XCTAssertFalse(basket.collecting)
        XCTAssertTrue(basket.contents.items.isEmpty)
    }

    @MainActor
    func testIdenticalExternalClipboardPixelsDoNotInheritEarlierScreenshotIdentity() async throws {
        let f = try CaptureFixture()
        let basket = FileBasketController(pasteboard: f.board, showWindows: false)
        let capture = RegionCapture(pasteboard: f.board)
        defer { basket.shutdown(); f.end() }
        AppState.connectBasketSources(basket, pins: f.pins, history: f.history, capture: capture, enabled: true)
        let raw = try f.png(), id = try f.shoot(raw)
        f.board.clearContents()
        XCTAssertTrue(f.board.setData(raw, forType: .png))
        basket.addFromClipboard()
        XCTAssertFalse(basket.hasCollectedImage(id))
        let editor = try XCTUnwrap(f.pins.editor(for: id))
        XCTAssertTrue(editor.apply(.mask, from: .zero, to: .init(x: 50, y: 50)))
        let external = try await onlyBasketFile(basket)
        XCTAssertEqual(try Data(contentsOf: external), raw)
        XCTAssertEqual(f.board.data(forType: .png), raw)
    }

    @MainActor
    func testCollectThreeShotsAfterOffersCloseKeepsLatestEditsAndDoesNotNeedHistory() async throws {
        let f = try CaptureFixture()
        let basket = FileBasketController(pasteboard: f.board, showWindows: false)
        let capture = RegionCapture(pasteboard: f.board)
        defer { basket.shutdown(); f.end() }
        f.history.setEnabled(false)
        AppState.connectBasketSources(basket, pins: f.pins, history: f.history, capture: capture, enabled: true)
        let raw = try f.png()
        let first = f.pins.receive(png: raw, at: .zero, stamp: f.board.changeCount)
        XCTAssertEqual(first.batch?.count, 1)
        let second = f.pins.receive(png: raw, at: .zero, stamp: f.board.changeCount)
        second.pin?()
        let id = try XCTUnwrap(second.image?.id)
        let third = f.pins.receive(png: raw, at: .zero, stamp: f.board.changeCount)
        XCTAssertNil(first.image?.png)
        XCTAssertNil(second.image?.png)
        XCTAssertTrue(f.history.results.isEmpty)
        let group = try XCTUnwrap(third.batch)
        XCTAssertEqual(group.count, 3)
        XCTAssertEqual(basket.recentScreenshots?.count, 3)
        XCTAssertTrue(basket.contents.items.isEmpty)
        let editor = try XCTUnwrap(f.pins.editor(for: id))
        XCTAssertTrue(editor.apply(.mask, from: .zero, to: .init(x: 66, y: 50)))
        let redacted = try RegionCapture.encodePNG(editor.image)
        XCTAssertNotEqual(raw, redacted)
        f.pins.close(id)
        f.board.clearContents()
        XCTAssertTrue(f.board.setString("后复制的文字", forType: .string))
        let stamp = f.board.changeCount
        group.add()
        basket.recentScreenshots?.add()
        for _ in 0..<200 where basket.collecting { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(basket.collecting)
        XCTAssertNil(basket.recentScreenshots)
        XCTAssertEqual(try basket.contents.urls.map { try Data(contentsOf: $0) }, [raw, redacted, raw])
        XCTAssertEqual(f.board.changeCount, stamp)
        XCTAssertEqual(try f.files(.pictures).count, 3)
        basket.copyAll()
        XCTAssertEqual(ClipboardHistory.readContent(from: f.board), .files(basket.contents.urls))
        basket.clear()
        group.add()
        XCTAssertFalse(basket.collecting)
        XCTAssertTrue(basket.contents.items.isEmpty)
    }

    @MainActor
    func testPickThreeOfFiveInCaptureOrderThenCollectTheRestWithoutChangingFileSelection() async throws {
        let f = try CaptureFixture()
        let basket = FileBasketController(pasteboard: f.board, showWindows: false)
        defer { basket.shutdown(); f.end() }
        f.pins.recentScreenshots.connect(to: basket)
        let existing = f.root.appendingPathComponent("existing.txt")
        try Data("已选文件".utf8).write(to: existing)
        basket.add([existing])
        let file = try XCTUnwrap(basket.contents.items.first)
        basket.toggleSelection(file)
        let images = try (1...5).map { try f.png(gray: CGFloat($0) / 5) }
        let ids = try images.map { png in
            try XCTUnwrap(f.pins.receive(png: png, at: .zero, stamp: f.board.changeCount).image?.id)
        }
        f.board.clearContents()
        XCTAssertTrue(f.board.setString("保留这段文字", forType: .string))
        let stamp = f.board.changeCount

        basket.showRecentScreenshots()
        XCTAssertEqual(basket.screenshotPicker?.selection, [])
        for index in [4, 0, 2] { basket.toggleScreenshot(ids[index]) }
        XCTAssertEqual(basket.screenshotPicker?.selection, [ids[0], ids[2], ids[4]])
        XCTAssertEqual(basket.selection, [file.id])
        basket.addSelectedScreenshots()
        try await waitForBasketWrites(basket)
        XCTAssertNil(basket.screenshotPicker)
        XCTAssertEqual(basket.recentScreenshots?.items.map(\.id), [ids[1], ids[3]])
        XCTAssertEqual(try basket.contents.urls.dropFirst().map { try Data(contentsOf: $0) },
                       [images[0], images[2], images[4]])

        basket.showRecentScreenshots()
        XCTAssertEqual(basket.screenshotPicker?.selection, [])
        basket.selectAllScreenshots()
        XCTAssertEqual(basket.screenshotPicker?.selection, [ids[1], ids[3]])
        basket.addSelectedScreenshots()
        try await waitForBasketWrites(basket)
        XCTAssertNil(basket.recentScreenshots)
        XCTAssertEqual(try basket.contents.urls.dropFirst().map { try Data(contentsOf: $0) },
                       [images[0], images[2], images[4], images[1], images[3]])
        XCTAssertEqual(basket.selection, [file.id])
        XCTAssertEqual(f.board.changeCount, stamp)
        XCTAssertEqual(f.board.string(forType: .string), "保留这段文字")
    }

    @MainActor
    func testScreenshotPickerDoesNotExpandAnExistingSelectionWhenAnotherShotArrives() async throws {
        let f = try CaptureFixture()
        let basket = FileBasketController(pasteboard: f.board, showWindows: false)
        defer { basket.shutdown(); f.end() }
        f.pins.recentScreenshots.connect(to: basket)
        let first = try f.shoot(f.png())
        let second = try f.shoot(f.png(gray: 0.5))
        let original = try XCTUnwrap(basket.recentScreenshots)
        basket.showRecentScreenshots()
        basket.selectAllScreenshots()
        let later = try f.shoot(f.png(gray: 0.25))
        XCTAssertFalse(original.addSelected([first, later]))
        XCTAssertFalse(basket.collecting)
        XCTAssertEqual(basket.screenshotPicker?.selection, [first, second])
        basket.addSelectedScreenshots()
        try await waitForBasketWrites(basket)
        XCTAssertEqual(basket.contents.items.count, 2)
        XCTAssertTrue(basket.hasCollectedImage(first))
        XCTAssertTrue(basket.hasCollectedImage(second))
        XCTAssertFalse(basket.hasCollectedImage(later))
        XCTAssertEqual(basket.recentScreenshots?.items.map(\.id), [later])
    }

    @MainActor
    func testEmptySelectionPreviewCancelHideAndInvalidationNeverCollectShots() throws {
        let f = try CaptureFixture()
        let basket = FileBasketController(pasteboard: f.board, showWindows: false)
        defer { basket.shutdown(); f.end() }
        f.pins.recentScreenshots.connect(to: basket)
        let id = try f.shoot(f.png())
        let group = try XCTUnwrap(basket.recentScreenshots)
        basket.showRecentScreenshots()
        basket.previewScreenshot(id)
        XCTAssertEqual(basket.screenshotPicker?.previewID, id)
        XCTAssertEqual(basket.screenshotPicker?.selection, [])
        basket.previewScreenshot(nil)
        XCTAssertNil(basket.screenshotPicker?.previewID)
        basket.addSelectedScreenshots()
        XCTAssertFalse(group.addSelected([]))
        XCTAssertFalse(basket.collecting)

        basket.showRecentScreenshots()
        basket.toggleScreenshot(id)
        basket.cancelScreenshotPicker()
        XCTAssertNil(basket.screenshotPicker)
        basket.showRecentScreenshots()
        XCTAssertEqual(basket.screenshotPicker?.selection, [])
        basket.toggleScreenshot(id)
        basket.hide()
        XCTAssertNil(basket.screenshotPicker)
        XCTAssertEqual(basket.recentScreenshots?.count, 1)

        basket.showRecentScreenshots()
        basket.toggleScreenshot(id)
        basket.previewScreenshot(id)
        group.dismiss()
        XCTAssertNil(basket.screenshotPicker)
        XCTAssertFalse(group.addSelected([id]))
        XCTAssertFalse(basket.collecting)
        XCTAssertTrue(basket.contents.items.isEmpty)
        XCTAssertEqual(try f.files(.pictures).count, 1)
    }

    @MainActor
    func testRedactingAPickedScreenshotInvalidatesOldThumbnailAndCollectsEditedPixels() async throws {
        let f = try CaptureFixture()
        let basket = FileBasketController(pasteboard: f.board, showWindows: false)
        defer { basket.shutdown(); f.end() }
        f.pins.recentScreenshots.connect(to: basket)
        let raw = try f.png(), id = try f.shoot(raw)
        let before = try XCTUnwrap(basket.recentScreenshots)
        let original = try XCTUnwrap(before.items.first)
        basket.showRecentScreenshots()
        basket.toggleScreenshot(id)
        let preview = await before.thumbnail(original, 320)
        XCTAssertNotNil(preview)
        let editor = try XCTUnwrap(f.pins.editor(for: id))
        XCTAssertTrue(editor.apply(.mask, from: .zero, to: .init(x: 72, y: 52)))
        let redacted = try RegionCapture.encodePNG(editor.image)
        let after = try XCTUnwrap(basket.recentScreenshots)
        let revised = try XCTUnwrap(after.items.first)
        XCTAssertEqual(revised.id, id)
        XCTAssertNotEqual(revised.revision, original.revision)
        let stale = await before.thumbnail(original, 320)
        let updated = await after.thumbnail(revised, 320)
        XCTAssertNil(stale)
        XCTAssertNotNil(updated)
        XCTAssertNotEqual(raw, redacted)
        basket.addSelectedScreenshots()
        let file = try await onlyBasketFile(basket)
        XCTAssertEqual(try Data(contentsOf: file), redacted)
        let removed = await after.thumbnail(revised, 320)
        XCTAssertNil(removed)
    }

    @MainActor
    func testSingleShotAndIgnoredBatchDoNotResurfaceAfterReconnect() async throws {
        let f = try CaptureFixture()
        let basket = FileBasketController(pasteboard: f.board, showWindows: false)
        let capture = RegionCapture(pasteboard: f.board)
        defer { basket.shutdown(); f.end() }
        func connect(_ enabled: Bool) {
            AppState.connectBasketSources(basket, pins: f.pins, history: f.history, capture: capture, enabled: enabled)
        }
        let raw = try f.png()
        connect(false)
        XCTAssertNil(f.pins.receive(png: raw, at: .zero, stamp: f.board.changeCount).batch)
        connect(true)
        let first = f.pins.receive(png: raw, at: .zero, stamp: f.board.changeCount)
        connect(true)
        let last = f.pins.receive(png: raw, at: .zero, stamp: f.board.changeCount)
        XCTAssertEqual(last.batch?.count, 2)
        first.batch?.dismiss()
        first.batch?.add()
        XCTAssertEqual(basket.recentScreenshots?.count, 2)
        XCTAssertFalse(basket.collecting)
        try XCTUnwrap(capture.basketAction(for: XCTUnwrap(last.image)))()
        _ = try await onlyBasketFile(basket)
        XCTAssertTrue(basket.hasCollectedImage(try XCTUnwrap(last.image?.id)))
        XCTAssertEqual(basket.recentScreenshots?.count, 1)
        basket.recentScreenshots?.dismiss()
        XCTAssertNil(basket.recentScreenshots)
        let pending = f.pins.receive(png: raw, at: .zero, stamp: f.board.changeCount)
        XCTAssertEqual(pending.batch?.count, 1)
        connect(false)
        connect(true)
        pending.batch?.add()
        XCTAssertNil(basket.recentScreenshots)
        XCTAssertFalse(basket.collecting)
        XCTAssertEqual(basket.contents.items.count, 1)
    }

    @MainActor
    func testRecentShotsAreBoundedExpireAndRetryOnlyFailedWrites() async throws {
        let f = try CaptureFixture()
        let basket = FileBasketController(pasteboard: f.board, showWindows: false)
        defer { basket.shutdown(); f.end() }
        let raw = try f.png()
        var editing = true
        let shots = ScreenshotBatch(countLimit: 3, byteLimit: raw.count * 2) { _ in !editing }
        shots.connect(to: basket)
        for _ in 0..<4 { shots.append(UUID(), png: Data([1])) }
        XCTAssertEqual(basket.recentScreenshots?.count, 3)
        shots.append(UUID(), png: raw)
        shots.append(UUID(), png: raw)
        XCTAssertEqual(basket.recentScreenshots?.count, 2)
        let failed = UUID()
        shots.append(failed, png: Data([1]))
        basket.recentScreenshots?.add()
        XCTAssertFalse(basket.collecting)
        editing = false
        basket.recentScreenshots?.add()
        _ = try await onlyBasketFile(basket)
        XCTAssertEqual(basket.recentScreenshots?.count, 1)
        shots.revise(failed, png: raw)
        basket.recentScreenshots?.add()
        for _ in 0..<200 where basket.collecting { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(basket.contents.items.count, 2)
        XCTAssertNil(basket.recentScreenshots)
        shots.connect(to: nil)
        let brief = ScreenshotBatch(interval: .milliseconds(20)) { _ in true }
        brief.connect(to: basket)
        let expired = try XCTUnwrap(brief.append(UUID(), png: raw))
        basket.showRecentScreenshots()
        basket.selectAllScreenshots()
        for _ in 0..<100 where basket.recentScreenshots != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(basket.recentScreenshots)
        XCTAssertNil(basket.screenshotPicker)
        expired.add()
        XCTAssertFalse(basket.collecting)
        XCTAssertEqual(basket.contents.items.count, 2)
    }

    @MainActor
    private func recordingWindow() async throws -> (NSWindow, CaptureWindow) {
        guard ProcessInfo.processInfo.environment["MACMOUSE_TEST_WINDOW_CAPTURE"] == "1",
              #available(macOS 15, *), CGPreflightScreenCaptureAccess(),
              let screen = NSScreen.screens.first else {
            throw XCTSkip("Requires an authorized local test process and MACMOUSE_TEST_WINDOW_CAPTURE=1")
        }
        let rect = CGRect(x: 120, y: 120, width: 320, height: 192)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .systemBlue
        window.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(350))
        let area = CGRect(x: window.frame.minX, y: screen.frame.maxY - window.frame.maxY, width: 320, height: 192)
        return (window, CaptureWindow(frame: area, id: CGWindowID(window.windowNumber), pid: getpid()))
    }

    /// Explicitly opt in on a Mac with screen capture access. Both filters are
    /// restricted to the fixture's window, with no desktop fallback or audio.
    @MainActor
    func testWindowOnlyCaptureAndRecordingToIsolatedArchive() async throws {
        let (window, fixture) = try await recordingWindow()
        defer { window.orderOut(nil) }
        let f = try CaptureFixture()
        defer { f.end() }
        let area = fixture.frame
        let capture = RegionCapture(pasteboard: f.board)
        let basket = FileBasketController(pasteboard: f.board, showWindows: false)
        defer { basket.shutdown() }
        AppState.connectBasketSources(basket, pins: f.pins, history: f.history, capture: capture, enabled: true)
        capture.onScreenshot = f.pins.receive
        f.archive.behavior = .pin
        let ok = await capture.copyRegion(area, window: fixture, showSuccess: false)
        XCTAssertTrue(ok)
        let id = try XCTUnwrap(f.history.results.first?.screenshotID)
        let editor = try XCTUnwrap(f.pins.editor(for: id))
        XCTAssertTrue(editor.apply(.mask, from: .zero, to: CGPoint(x: 52, y: 64)))
        let written = try XCTUnwrap(f.files(.pictures).first)
        XCTAssertEqual(try Data(contentsOf: written), f.board.data(forType: .png))
        let recorder = RegionRecorder(includingWindow: fixture.id, pasteboard: f.board)
        recorder.resolveDirectory = f.archive.recordingDirectory
        let start = CGRect(origin: area.origin, size: CGSize(width: 96, height: 96))
        var addRecording: (() -> Void)?
        recorder.onSaved = { url, final, copied in
            XCTAssertEqual(final, start.offsetBy(dx: 192, dy: 96))
            f.history.recordRecording(url, copied: copied)
            addRecording = capture.recordingBasketAction(for: url)
            return true
        }
        recorder.onFeedback = { XCTFail($0) }
        let tiles = RecordingTiles(frame: CGRect(origin: .zero, size: area.size))
        window.contentView = tiles
        tiles.display()
        let controls = recorder.controls
        func waitForPhase(_ phase: RecordingControls.Phase) async throws {
            for _ in 0..<100 where recorder.isRecording && controls.phase != phase {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(controls.phase, phase)
        }
        recorder.start(in: start)
        try await waitForPhase(.running)
        try await tiles.animateForOneSecond()

        // Drag from red to blue, lingering over green. No green frames
        // should enter the file, and release must resume without a click.
        XCTAssertEqual(controls.beginMove?(), true)
        controls.moveBy?(CGSize(width: 96, height: 0))
        XCTAssertEqual(controls.phase, .moving)
        let dragging = controls.time()
        try await tiles.animateForOneSecond()
        XCTAssertEqual(controls.time(), dragging)
        controls.moveBy?(CGSize(width: 192, height: 0))
        controls.endMove?(false)
        try await waitForPhase(.running)
        try await tiles.animateForOneSecond()

        // With an explicit pause, moving down to yellow must stay paused.
        controls.togglePause?()
        try await waitForPhase(.paused)
        let frozen = controls.time()
        XCTAssertEqual(controls.beginMove?(), true)
        controls.moveBy?(CGSize(width: 0, height: -96))
        controls.endMove?(false)
        try await waitForPhase(.paused)
        try await Task.sleep(for: .milliseconds(1150))
        XCTAssertEqual(controls.phase, .paused)
        XCTAssertEqual(controls.time(), frozen)
        controls.togglePause?()
        try await waitForPhase(.running)
        try await tiles.animateForOneSecond()
        recorder.stop()
        for _ in 0..<130 where recorder.isRecording { try await Task.sleep(for: .milliseconds(100)) }
        let movie = try XCTUnwrap(recorder.lastRecording)
        XCTAssertEqual(movie.pathExtension, "mp4")
        XCTAssertGreaterThan(try movie.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0, 0)
        XCTAssertEqual(try f.files(.movies).map { $0.resolvingSymlinksInPath().path }, [movie.resolvingSymlinksInPath().path])
        XCTAssertEqual(f.history.results.first?.content, .files([movie]))
        XCTAssertEqual(ClipboardHistory.readContent(from: f.board), .files([movie]))
        XCTAssertTrue(basket.contents.items.isEmpty)
        let stamp = f.board.changeCount
        basket.recentScreenshots?.add()
        try XCTUnwrap(addRecording)()
        let added = basket.contents.items
        XCTAssertTrue(added.isEmpty, "录屏应等待之前的截图按顺序写入")
        for _ in 0..<200 where basket.collecting { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(basket.contents.items.count, 2)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(basket.contents.urls.first)), try Data(contentsOf: written))
        XCTAssertEqual(basket.contents.urls.last, movie)
        addRecording?()
        XCTAssertEqual(basket.contents.items.count, 2)
        XCTAssertEqual(f.board.changeCount, stamp)
        basket.clear()
        AppState.connectBasketSources(basket, pins: f.pins, history: f.history, capture: capture, enabled: false)
        addRecording?()
        XCTAssertNil(capture.recordingBasketAction(for: movie))
        XCTAssertTrue(basket.contents.items.isEmpty)
        let length = try await AVURLAsset(url: movie).load(.duration).seconds
        XCTAssertGreaterThan(length, 1.6)
        XCTAssertLessThan(length, 3.75)
        let gif = try await RecordingMedia.exportGIF(movie)
        let frames = try XCTUnwrap(CGImageSourceCreateWithURL(gif as CFURL, nil))
        XCTAssertGreaterThan(CGImageSourceGetCount(frames), 12)
        var sequence: [String] = []
        for index in 0..<CGImageSourceGetCount(frames) {
            let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(frames, index, nil))
            let center = NSBitmapImageRep(cgImage: frame).colorAt(x: frame.width / 2, y: frame.height / 2)
            let color = try XCTUnwrap(center?.usingColorSpace(.sRGB))
            let tile: String
            if color.blueComponent > 0.6 { tile = "blue" }
            else if color.redComponent > 0.6 { tile = color.greenComponent > 0.6 ? "yellow" : "red" }
            else { tile = "unexpected" }
            if sequence.last != tile { sequence.append(tile) }
        }
        XCTAssertEqual(sequence, ["red", "blue", "yellow"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: movie.path))
    }

    @MainActor
    func testFastMoveCancellationAndStopDuringDrag() async throws {
        let (window, fixture) = try await recordingWindow()
        defer { window.orderOut(nil) }
        let f = try CaptureFixture()
        defer { f.end() }
        let tiles = RecordingTiles(frame: CGRect(origin: .zero, size: fixture.frame.size))
        window.contentView = tiles
        let start = CGRect(origin: fixture.frame.origin, size: CGSize(width: 96, height: 96))
        let recorder = RegionRecorder(includingWindow: fixture.id, pasteboard: f.board)
        let controls = recorder.controls
        recorder.resolveDirectory = f.archive.recordingDirectory
        recorder.onFeedback = { XCTFail($0) }
        recorder.onSaved = { _, area, _ in
            XCTAssertEqual(area, start.offsetBy(dx: 192, dy: 0))
            return true
        }
        recorder.start(in: start)
        for step in 0..<3 {
            for _ in 0..<100 where recorder.isRecording && controls.phase != .running {
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertEqual(controls.phase, .running)
            try await tiles.animateForOneSecond()
            XCTAssertEqual(controls.beginMove?(), true)
            XCTAssertFalse(controls.canToggle)
            controls.moveBy?(CGSize(width: step == 0 ? 192 : -96, height: 0))
            if step == 2 {
                // Stop while the writer is still finalizing. The subsequent
                // mouse-up must not change the crop or reattach the writer.
                recorder.stop()
            }
            controls.endMove?(step == 1)
        }
        for _ in 0..<130 where recorder.isRecording { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(recorder.isRecording)
        XCTAssertNil(controls.beginMove)
        let movie = try XCTUnwrap(recorder.lastRecording)
        let length = try await AVURLAsset(url: movie).load(.duration).seconds
        XCTAssertGreaterThan(length, 1.9)
        XCTAssertEqual(try f.files(.movies).count, 1)
    }

    @MainActor
    func testEditsReplaceArchiveClipboardAndOriginalHistoryEntry() async throws {
        let f = try CaptureFixture()
        defer { f.end() }
        let initial = try f.png(), id = try f.shoot(initial)
        let originalURL = try XCTUnwrap(f.files(.pictures).first)
        let editor = try XCTUnwrap(f.pins.editor(for: id))
        XCTAssertTrue(editor.apply(.mask, from: .zero, to: CGPoint(x: 72, y: 80)))
        XCTAssertTrue(editor.apply(.crop, from: .zero, to: CGPoint(x: 100, y: 80)))
        let flat = try XCTUnwrap(f.board.data(forType: .png))
        XCTAssertNotEqual(flat, initial)
        XCTAssertEqual(try f.files(.pictures), [originalURL])
        XCTAssertEqual(try Data(contentsOf: originalURL), flat)
        XCTAssertEqual(f.history.results.count, 1)
        XCTAssertEqual(f.history.results.first?.screenshotID, id)
        guard case .image(let data, _, 100, 80) = f.history.results.first?.content else {
            return XCTFail("Expected a flattened crop in history")
        }
        XCTAssertEqual(data, flat)
        f.pins.close(id)
        f.history.pin(try XCTUnwrap(f.history.results.first))
        XCTAssertEqual(f.pins.editor(for: id)?.image.width, 100)
        XCTAssertEqual(f.pins.count, 1)
        XCTAssertTrue(try XCTUnwrap(f.pins.editor(for: id)).apply(.rectangle, from: .zero, to: CGPoint(x: 12, y: 12)))
        XCTAssertEqual(try f.files(.pictures), [originalURL])
        XCTAssertEqual(try Data(contentsOf: originalURL), f.board.data(forType: .png))
    }

    @MainActor
    func testOutsideClickAndClosingAllPinsNeverCopyDraftsOrDeleteArchives() async throws {
        let f = try CaptureFixture()
        defer { f.end() }
        let data = try f.png()
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let draft = UUID()
        f.pins.pin(image, id: draft, at: .zero, draft: true, png: data)
        f.pins.pin(image, id: UUID(), at: .zero)
        let editor = try XCTUnwrap(f.pins.editor(for: draft))
        let stamp = f.board.changeCount
        editor.edit()
        XCTAssertTrue(editor.isEditing)
        editor.dismissControlsForOutsideClick()
        XCTAssertFalse(editor.isEditing)
        XCTAssertTrue(editor.isDraft)
        XCTAssertEqual(f.board.changeCount, stamp)
        f.pins.showOverview()
        f.pins.overview.closeAll()
        XCTAssertTrue(f.pins.overview.confirmingClose)
        XCTAssertEqual(f.pins.count, 2)
        f.pins.overview.cancelClose()
        f.pins.overview.closeAll()
        f.pins.overview.closeAll()
        XCTAssertEqual(f.pins.count, 0)
        XCTAssertEqual(f.board.changeCount, stamp)
        f.pins.pin(image, id: UUID(), at: .zero)
        f.pins.showOverview()
        f.pins.overview.closeAll()
        XCTAssertEqual(f.pins.count, 0)
    }

    @MainActor
    func testDraftNeverWritesUntilCommitAndLaterUserCopyWins() async throws {
        let f = try CaptureFixture()
        defer { f.end() }
        let png = try f.png()
        f.archive.behavior = .review
        let stamp = f.board.changeCount
        let result = f.pins.receive(png: png, at: .zero, stamp: stamp)
        XCTAssertFalse(result.copied)
        XCTAssertFalse(result.needsOffer)
        XCTAssertEqual(f.pins.count, 1)
        let id = UUID()
        let src = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        f.pins.pin(try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil)), id: id, at: .zero, draft: true, png: png)
        let editor = try XCTUnwrap(f.pins.editor(for: id))
        XCTAssertTrue(editor.apply(.mask, from: .zero, to: CGPoint(x: 40, y: 40)))
        XCTAssertEqual(f.board.changeCount, stamp)
        XCTAssertNil(f.pins.export([id]))
        XCTAssertTrue(f.history.results.isEmpty)
        XCTAssertTrue(try f.files(.pictures).isEmpty)
        editor.edit()
        editor.perform(.done)
        XCTAssertTrue(editor.isDraft)
        XCTAssertTrue(editor.isSaving)
        await f.pins.waitForDraftSaves()
        XCTAssertFalse(editor.isDraft)
        XCTAssertFalse(editor.isEditing)
        let archived = try XCTUnwrap(f.files(.pictures).first)
        XCTAssertNotEqual(f.board.data(forType: .png), png)
        XCTAssertEqual(try Data(contentsOf: archived), f.board.data(forType: .png))
        f.board.clearContents()
        XCTAssertTrue(f.board.setString("newer", forType: .string))
        XCTAssertTrue(editor.apply(.mask, from: .zero, to: CGPoint(x: 72, y: 80)))
        XCTAssertEqual(f.board.string(forType: .string), "newer")
        let latest = try XCTUnwrap(f.pins.export([id])?.first)
        f.archive.flush()
        XCTAssertEqual(try Data(contentsOf: latest), try Data(contentsOf: archived))
    }

    @MainActor
    func testFailedDraftSaveKeepsPrivatePixelsAndRetryRespectsNewCopy() async throws {
        let f = try CaptureFixture()
        let basket = FileBasketController(pasteboard: f.board, showWindows: false)
        defer { basket.shutdown(); f.end() }
        f.pins.recentScreenshots.connect(to: basket)
        var offer: ScreenshotPins.OfferedImage?
        f.pins.onReviewedScreenshot = { image, copied, group in
            XCTAssertFalse(copied)
            XCTAssertEqual(group?.count, 1)
            offer = image
            return true
        }
        let png = try f.png(), id = UUID()
        let src = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        f.pins.pin(try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil)), id: id, at: .zero, draft: true, png: png)
        let editor = try XCTUnwrap(f.pins.editor(for: id))
        let folder = f.archive.directory(.pictures)
        try FileManager.default.removeItem(at: folder)
        try Data([1]).write(to: folder)
        let stamp = f.board.changeCount
        editor.edit()
        editor.perform(.done)
        XCTAssertFalse(editor.apply(.mask, from: .zero, to: CGPoint(x: 40, y: 40)))
        await f.pins.waitForDraftSaves()
        XCTAssertTrue(editor.isDraft && editor.isEditing)
        XCTAssertFalse(editor.isSaving)
        XCTAssertNil(offer)
        XCTAssertNil(basket.recentScreenshots)
        XCTAssertNil(f.pins.export([id]))
        XCTAssertEqual(f.board.changeCount, stamp)
        XCTAssertTrue(f.history.results.isEmpty)
        try FileManager.default.removeItem(at: folder)
        XCTAssertTrue(editor.apply(.mask, from: .zero, to: CGPoint(x: 50, y: 60)))
        editor.perform(.done)
        f.board.clearContents()
        XCTAssertTrue(f.board.setString("new copy", forType: .string))
        await f.pins.waitForDraftSaves()
        XCTAssertFalse(editor.isDraft)
        XCTAssertEqual(try f.files(.pictures).count, 1)
        XCTAssertNotNil(offer)
        XCTAssertNotEqual(offer?.png, png)
        try XCTUnwrap(basket.recentScreenshots).add()
        let file = try await onlyBasketFile(basket)
        XCTAssertEqual(try Data(contentsOf: file), offer?.png)
        XCTAssertEqual(f.board.string(forType: .string), "new copy")
    }

    @MainActor
    func testQuitArchivesOnlyConfirmedDraftsAndNeverCopiesThem() async throws {
        let f = try CaptureFixture()
        let basket = FileBasketController(pasteboard: f.board, showWindows: false)
        defer { basket.shutdown(); f.end() }
        f.pins.recentScreenshots.connect(to: basket)
        let png = try f.png()
        f.archive.behavior = .review
        let stamp = f.board.changeCount
        for _ in 0..<2 { _ = f.pins.receive(png: png, at: .zero, stamp: stamp) }
        let approved = f.pins.draftIDs
        f.pins.returnToDrafts()
        XCTAssertEqual(f.pins.overview.selection, approved)
        XCTAssertTrue(try f.files(.pictures).isEmpty)
        _ = f.pins.receive(png: png, at: .zero, stamp: stamp)
        let first = await f.pins.saveDraftsForQuit(approved)
        XCTAssertFalse(first)
        XCTAssertEqual(try f.files(.pictures).count, 2)
        XCTAssertEqual(f.pins.draftIDs.count, 1)
        let second = await f.pins.saveDraftsForQuit(f.pins.draftIDs)
        XCTAssertTrue(second)
        XCTAssertNil(basket.recentScreenshots)
        XCTAssertEqual(try f.files(.pictures).count, 3)
        XCTAssertEqual(f.board.changeCount, stamp)
        XCTAssertTrue(f.history.results.isEmpty)
    }

    @MainActor
    func testCollectMixedFilesAndPinGroupUsesLatestEditsAndRejectsDrafts() async throws {
        let f = try CaptureFixture()
        let basket = FileBasketController(pasteboard: f.board, showWindows: false)
        defer { basket.shutdown(); f.end() }
        f.pins.onImageRevision = { id, data in basket.refreshCollectedImage(data, id: id) }
        let raw = try f.png(), first = try f.shoot(raw), second = try f.shoot(raw)
        let src = try XCTUnwrap(CGImageSourceCreateWithData(raw as CFData, nil))
        let draft = UUID()
        f.pins.pin(try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil)), id: draft, at: .zero, draft: true)
        let note = f.root.appendingPathComponent("note.txt")
        try Data("sample".utf8).write(to: note)
        f.board.clearContents()
        f.board.setString("other", forType: .string)
        basket.collect([note])
        f.pins.collect([first, draft], in: basket)
        XCTAssertFalse(basket.hasCollectedImage(first))
        XCTAssertFalse(basket.hasCollectedImage(draft))
        f.pins.collect([second, first], in: basket)
        let editor = try XCTUnwrap(f.pins.editor(for: second))
        XCTAssertTrue(editor.apply(.mask, from: .zero, to: .init(x: 20, y: 20)))
        XCTAssertTrue(editor.apply(.crop, from: .zero, to: .init(x: 60, y: 40)))
        let edited = try RegionCapture.encodePNG(editor.image)
        f.pins.close(second)
        for _ in 0..<100 where basket.collecting { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertEqual(f.board.string(forType: .string), "other")
        basket.pasteAll()
        XCTAssertEqual(f.board.string(forType: .string), "other", "No paste target was installed")
        basket.copyAll()
        guard case let .files(files) = ClipboardHistory.readContent(from: f.board), files.count == 3 else {
            return XCTFail("Expected a text file and two separate PNG attachments")
        }
        XCTAssertEqual(files[0], note)
        XCTAssertEqual(try Data(contentsOf: files[1]), edited)
        XCTAssertEqual(try Data(contentsOf: files[2]), raw)
    }

    @MainActor
    func testSelectionReturnsWithLatestPixelsAfterAnotherEdit() async throws {
        let f = try CaptureFixture()
        defer { f.end() }
        let png = try f.png()
        let first = try f.shoot(png), second = try f.shoot(png)
        f.pins.showOverview(selection: [])
        let overview = f.pins.overview
        overview.click(second)
        overview.click(first)
        overview.edit(first)
        let editor = try XCTUnwrap(f.pins.editor(for: first))
        XCTAssertTrue(editor.apply(.mask, from: .zero, to: CGPoint(x: 20, y: 30)))
        XCTAssertTrue(editor.apply(.crop, from: .zero, to: CGPoint(x: 64, y: 64)))
        editor.perform(.done)
        XCTAssertEqual(overview.selection, [second, first])
        XCTAssertEqual(overview.items.map(\.image.width), [64, 144])
        let group = overview.order.dragGroup(for: first)
        XCTAssertEqual(group, [second, first])
        let files = try XCTUnwrap(overview.export(group))
        XCTAssertEqual(try Data(contentsOf: files[0]), png)
        let latest = try XCTUnwrap(f.history.results.first { $0.screenshotID == first })
        guard case .image(let bytes, _, 64, 64) = latest.content else { return XCTFail("Expected a crop") }
        XCTAssertEqual(try Data(contentsOf: files[1]), bytes)
        XCTAssertEqual(f.board.data(forType: .png), png)
    }

    @MainActor
    func testTenEditsExportInSelectionOrderAndNeverUseAnOlderFile() async throws {
        let f = try CaptureFixture()
        defer { f.end() }
        f.archive.behavior = .pin
        let png = try f.png()
        let ids = try (0..<10).map { _ in try f.shoot(png) }
        XCTAssertEqual(f.pins.count, 10)
        for (index, id) in ids.enumerated() {
            let editor = try XCTUnwrap(f.pins.editor(for: id))
            XCTAssertTrue(editor.apply(.mask, from: .zero, to: CGPoint(x: 12, y: 60)))
            XCTAssertTrue(editor.apply(.crop, from: .zero, to: CGPoint(x: 50 + index, y: 60)))
        }
        XCTAssertEqual(try f.files(.pictures).count, 10)
        let files = try XCTUnwrap(f.pins.export(ids.reversed()))
        XCTAssertEqual(Set(files).count, 10)
        for (index, file) in files.enumerated() {
            let src = try XCTUnwrap(CGImageSourceCreateWithURL(file as CFURL, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(src, 0, nil))
            XCTAssertEqual(image.width, 59 - index)
            XCTAssertEqual(image.height, 60)
            let rgba = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            rgba.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let bytes = try XCTUnwrap(rgba.data?.assumingMemoryBound(to: UInt8.self))
            XCTAssertEqual(Array(UnsafeBufferPointer(start: bytes, count: 4)), [0, 0, 0, 255])
        }
        let firstExport = try Data(contentsOf: files[0])
        f.pins.close(ids[9])
        XCTAssertNil(f.pins.export(ids))
        XCTAssertEqual(try Data(contentsOf: files[0]), firstExport)
        f.pins.shutdown()
        XCTAssertFalse(FileManager.default.fileExists(atPath: files[0].path))
    }

    @MainActor
    func testEncodingFailureInvalidatesOnlyThePreviousOwnedRevision() async throws {
        let f = try CaptureFixture()
        defer { f.end() }
        let id = try f.shoot(f.png())
        f.history.updateScreenshot(id: id, png: Data())
        XCTAssertNil(f.board.data(forType: .png))
        XCTAssertTrue(f.history.results.isEmpty)
        let another = try f.shoot(f.png())
        f.board.clearContents()
        f.board.setString("newer", forType: .string)
        f.history.invalidateScreenshot(id: another)
        XCTAssertEqual(f.board.string(forType: .string), "newer")
        XCTAssertTrue(f.history.results.isEmpty)
    }

    @MainActor
    func testLocalSettingsTextLimitAndChangedFilesSurviveRotation() async throws {
        let f = try CaptureFixture()
        defer { f.end() }
        f.archive.archiveText = false
        f.archive.saveText("disabled")
        XCTAssertTrue(try f.files(.text).isEmpty)
        f.board.clearContents()
        f.board.setString("copied before opt-in", forType: .string)
        f.archive.archiveText = true
        f.history.recordChanges()
        XCTAssertTrue(try f.files(.text).isEmpty)
        f.board.clearContents()
        f.board.setString("first", forType: .string)
        f.history.recordChanges()
        let saved = try XCTUnwrap(f.files(.text).first)
        try Data("user edit".utf8).write(to: saved, options: .atomic)
        let reopened = CaptureArchive(support: f.support, defaults: f.defaults)
        XCTAssertEqual(reopened.root.path, f.location.path)
        XCTAssertEqual(try reopened.recordingDirectory().lastPathComponent, "视频")
        for i in 1...52 { reopened.saveText("测试 \(i)") }
        reopened.flush()
        let texts = try Set(f.files(.text).map { try String(contentsOf: $0, encoding: .utf8) })
        XCTAssertEqual(texts.count, 51)
        XCTAssertTrue(texts.contains("user edit"))
        XCTAssertFalse(texts.contains("测试 2"))
        XCTAssertTrue(texts.contains("测试 52"))
    }

    @MainActor
    func testNeverOverwriteAnExternallyReplacedArchiveOrFollowCategoryLink() async throws {
        let f = try CaptureFixture()
        defer { f.end() }
        let id = try f.shoot(f.png())
        let url = try XCTUnwrap(f.files(.pictures).first)
        try Data("user".utf8).write(to: url, options: .atomic)
        XCTAssertTrue(try XCTUnwrap(f.pins.editor(for: id)).apply(.mask, from: .zero, to: CGPoint(x: 30, y: 30)))
        XCTAssertEqual(try f.files(.pictures).count, 2)
        XCTAssertEqual(try Data(contentsOf: url), Data("user".utf8))
        let fm = FileManager.default
        let suspicious = f.root.appendingPathComponent("other")
        try fm.createDirectory(at: suspicious, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: suspicious.appendingPathComponent("图片"), withDestinationURL: f.root)
        f.archive.setRoot(suspicious)
        XCTAssertEqual(f.archive.root.path, f.location.path)
    }
}
