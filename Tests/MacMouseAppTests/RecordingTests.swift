import AppKit
import AVFoundation
import ImageIO
import SwiftUI
import XCTest
@testable import MacMouseApp

final class RecordingTests: XCTestCase {
    func testDiskReserveIncludesTheCostOfJoiningSegments() {
        let unit = RecordingSpace.megabyte
        XCTAssertEqual(RecordingSpace.startMinimum, 512 * unit)
        XCTAssertEqual(RecordingSpace.level(free: nil), .normal)
        XCTAssertEqual(RecordingSpace.level(free: 1024 * unit), .normal)
        XCTAssertEqual(RecordingSpace.level(free: 1024 * unit, mergeBytes: 512 * unit), .low)
        XCTAssertEqual(RecordingSpace.level(free: 256 * unit), .low)
        XCTAssertEqual(RecordingSpace.level(free: 256 * unit, mergeBytes: 1), .stop)
        XCTAssertEqual(RecordingSpace.level(free: 1024 * unit, mergeBytes: 2048 * unit), .stop)
    }

    @MainActor
    func testAutomaticRecordingCopyHonorsNewerContentAndExplicitCopyCanOverride() async throws {
        let board = NSPasteboard.withUniqueName()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        try Data([1]).write(to: url)
        defer { board.releaseGlobally(); try? FileManager.default.removeItem(at: url) }
        let recorder = RegionRecorder(pasteboard: board)
        let stamp = board.changeCount
        board.clearContents()
        XCTAssertTrue(board.setString("newer", forType: .string))
        XCTAssertFalse(recorder.copyRecording(url, ifUnchanged: stamp))
        XCTAssertEqual(board.string(forType: .string), "newer")
        XCTAssertTrue(recorder.copyRecording(url))
        XCTAssertEqual(ClipboardHistory.readContent(from: board), .files([url]))
        let after = board.changeCount
        XCTAssertFalse(recorder.copyRecording(url.appendingPathExtension("missing")))
        XCTAssertEqual(after, board.changeCount)
        XCTAssertTrue(recorder.copyRecording(url, ifUnchanged: after))
    }

    func testRecoveryRequiresUnlockedTicketAndOwnedRegularFragments() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let registry = root.appendingPathComponent("tickets")
        defer { try? fm.removeItem(at: root) }
        let untracked = try RecordingFiles(directory: root)
        try Data([1]).write(to: untracked.part(1))
        let active = try RecordingFiles(directory: root, registry: registry)
        try Data([1]).write(to: active.part(1))
        XCTAssertTrue(RecordingRecovery.find(in: root, registry: registry).isEmpty)
        try active.forget()
        func interrupt(_ customize: (RecordingFiles) throws -> Void) throws {
            let files = try RecordingFiles(directory: root, registry: registry)
            try customize(files)
        }
        try interrupt {
            try Data([1]).write(to: $0.part(1))
            try $0.forget()
        }
        try interrupt { try fm.createSymbolicLink(at: $0.part(1), withDestinationURL: untracked.part(1)) }
        try interrupt {
            try Data([1]).write(to: $0.part(1))
            try Data([2]).write(to: $0.stage.appendingPathComponent("unrelated.mp4"))
        }
        XCTAssertTrue(RecordingRecovery.find(in: root, registry: registry).isEmpty)
        XCTAssertEqual(try Data(contentsOf: untracked.part(1)), Data([1]))
    }

    @MainActor
    func testRecoveryRejectsReplacedDirectoryWhileAwaitingConfirmation() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Requires macOS 15") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let registry = root.appendingPathComponent("tickets")
        defer { try? fm.removeItem(at: root) }
        func interrupt() throws {
            let files = try RecordingFiles(directory: root, registry: registry)
            try Data([1]).write(to: files.part(1))
        }
        try interrupt()
        let claim = try XCTUnwrap(RecordingRecovery.find(in: root, registry: registry).first)
        try fm.moveItem(at: claim.stage, to: root.appendingPathComponent("moved"))
        try fm.createDirectory(at: claim.stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let file = try XCTUnwrap(claim.parts.first)
        try Data([2]).write(to: file)
        do {
            _ = try await claim.restore()
            XCTFail("A replaced folder must not be moved")
        } catch {
            XCTAssertEqual(try Data(contentsOf: file), Data([2]))
        }
    }

    @MainActor
    func testCrashRecoveryJoinsReadableClipsPreservingOriginalsAndSkippingIncompleteTail() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Requires macOS 15") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let registry = root.appendingPathComponent("tickets")
        defer { try? fm.removeItem(at: root) }
        func interrupt() async throws {
            let files = try RecordingFiles(directory: root, registry: registry)
            try await Self.makeMovie(files.part(1), red: true, count: 6)
            try await Self.makeMovie(files.part(2), red: false, count: 4)
            try Data([1]).write(to: files.part(3))
        }
        try await interrupt()
        let claim = try XCTUnwrap(RecordingRecovery.find(in: root, registry: registry).first)
        XCTAssertEqual(claim.parts.count, 3)
        XCTAssertTrue(RecordingRecovery.find(in: root, registry: registry).isEmpty)
        let result = try await claim.restore()
        let movie = try XCTUnwrap(result)
        let duration = try await AVURLAsset(url: movie).load(.duration)
        XCTAssertEqual(duration.seconds, 1, accuracy: 0.03)
        XCTAssertTrue(RecordingRecovery.find(in: root, registry: registry).isEmpty)
        let clips = movie.deletingPathExtension().appendingPathExtension("片段")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: clips.path).count, 3)
    }

    func testMoveKeepsSizeOnOriginalDisplayAndIgnoresLateEvents() {
        let screen = CGRect(x: -1920, y: -420, width: 1920, height: 1080)
        let area = CGRect(x: -1300, y: -120, width: 500, height: 300)
        var move = RecordingMove(area: area, bounds: screen, resume: true)
        move.update(CGSize(width: -3000, height: 1000))
        XCTAssertEqual(move.target, CGRect(origin: screen.origin, size: area.size))
        move.update(CGSize(width: 2000, height: -3000))
        XCTAssertEqual(move.target, CGRect(x: -500, y: 360, width: 500, height: 300))
        move.update(CGSize(width: 90, height: 60))
        XCTAssertEqual(move.target, area.offsetBy(dx: 90, dy: -60))
        move.release(cancelled: false)
        move.update(.zero)
        move.release(cancelled: true)
        XCTAssertEqual(move.target, area.offsetBy(dx: 90, dy: -60))
        XCTAssertTrue(move.resume)

        var paused = RecordingMove(area: area, bounds: screen, resume: false)
        paused.update(CGSize(width: 30, height: 75))
        paused.release(cancelled: true)
        XCTAssertFalse(paused.resume)
        XCTAssertEqual(paused.target, area)
    }

    @MainActor
    func testHandleIgnoresClicksAndTracksFromPressEvenAsBarMoves() throws {
        _ = NSApplication.shared
        let controls = RecordingControls()
        controls.set(.running)
        let panel = NSPanel(contentRect: CGRect(origin: CGPoint(x: 120, y: 90), size: RecordingBar.size),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isMovableByWindowBackground = true
        let host = NSHostingView(rootView: RecordingBar(controls: controls))
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        func findHandle(_ view: NSView) -> RecordingMoveHandle.Handle? {
            if let handle = view as? RecordingMoveHandle.Handle { return handle }
            for child in view.subviews {
                if let handle = findHandle(child) { return handle }
            }
            return nil
        }
        let handle = try XCTUnwrap(findHandle(host))
        let hit = handle.convert(CGPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
        XCTAssertTrue(host.hitTest(hit) === handle)
        XCTAssertFalse(handle.mouseDownCanMoveWindow)
        var starts = 0, releases: [Bool] = [], deltas: [CGSize] = []
        controls.beginMove = { starts += 1; controls.set(.moving); return true }
        controls.moveBy = { deltas.append($0) }
        controls.endMove = { releases.append($0); controls.set(.running) }
        func mouse(_ type: NSEvent.EventType, x: CGFloat = 0, y: CGFloat = 0) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: CGPoint(x: hit.x + x, y: hit.y + y),
                                             modifierFlags: [], timestamp: 1, windowNumber: panel.windowNumber,
                                             context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        handle.mouseDown(with: try mouse(.leftMouseDown))
        handle.mouseDragged(with: try mouse(.leftMouseDragged, x: 1))
        handle.mouseUp(with: try mouse(.leftMouseUp))
        XCTAssertEqual(starts, 0)
        handle.mouseDown(with: try mouse(.leftMouseDown))
        handle.mouseDragged(with: try mouse(.leftMouseDragged, x: 16, y: 12))
        host.layoutSubtreeIfNeeded()
        XCTAssertTrue(findHandle(host) === handle)
        panel.setFrameOrigin(CGPoint(x: panel.frame.minX + 16, y: panel.frame.minY + 12))
        handle.mouseUp(with: try mouse(.leftMouseUp, x: 4, y: -14))
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(deltas, [CGSize(width: 16, height: 12), CGSize(width: 20, height: -2)])
        XCTAssertEqual(releases, [false])
        handle.mouseDown(with: try mouse(.leftMouseDown))
        handle.mouseDragged(with: try mouse(.leftMouseDragged, x: 18))
        handle.rightMouseDown(with: try mouse(.rightMouseDown))
        handle.mouseUp(with: try mouse(.leftMouseUp))
        XCTAssertEqual(releases, [false, true])
        handle.mouseDown(with: try mouse(.leftMouseDown))
        handle.mouseDragged(with: try mouse(.leftMouseDragged, x: 18))
        handle.mouseUp(with: try mouse(.leftMouseUp))
        XCTAssertEqual(releases, [false, true, false])
    }

    @MainActor
    func testClockExcludesPausesAndFinalization() {
        let controls = RecordingControls()
        controls.set(.preparing, now: 1)
        controls.set(.running, now: 10)
        XCTAssertEqual(controls.time(now: 15), "00:05")
        controls.set(.pausing, now: 27)
        XCTAssertFalse(controls.canToggle)
        controls.set(.paused, now: 29)
        XCTAssertTrue(controls.canToggle)
        XCTAssertEqual(controls.time(now: 900), "00:17")
        controls.set(.running, now: 901)
        XCTAssertEqual(controls.time(now: 946), "01:02")
        controls.set(.saving, now: 4502)
        XCTAssertEqual(controls.time(now: 6892), "1:00:18")
        controls.set(.preparing, now: 7000)
        XCTAssertEqual(controls.time(now: 7031), "00:00")
    }

    @MainActor
    func testBarPrefersOutsideTopAndStaysOnSecondaryDisplay() {
        let screen = CGRect(x: -1610, y: -310, width: 1560, height: 900)
        let size = RecordingBar.size
        let area = CGRect(x: -1320, y: -120, width: 640, height: 370)
        let frame = RecordingOverlay.position(area: area, size: size, visible: screen)
        XCTAssertEqual(frame.midX, area.midX)
        XCTAssertGreaterThan(frame.minY, area.maxY)
        let top = CGRect(x: -100, y: 440, width: 50, height: 150)
        let below = RecordingOverlay.position(area: top, size: size, visible: screen)
        XCTAssertTrue(screen.contains(below))
        XCTAssertLessThan(below.maxY, top.minY)
        let full = RecordingOverlay.position(area: screen, size: size, visible: screen)
        XCTAssertEqual(full.maxY, screen.maxY)
        XCTAssertTrue(screen.contains(full))
    }

    @MainActor
    func testMaskLeavesSelectedPixelsTransparent() throws {
        _ = NSApplication.shared
        let mask = RecordingMask(size: CGSize(width: 256, height: 180),
                                 area: CGRect(x: 48, y: 50, width: 160, height: 80))
        let bitmap = try XCTUnwrap(mask.bitmapImageRepForCachingDisplay(in: mask.bounds))
        mask.cacheDisplay(in: mask.bounds, to: bitmap)
        let middle = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
        XCTAssertEqual(middle.alphaComponent, 0, accuracy: 0.01)
        let outside = try XCTUnwrap(bitmap.colorAt(x: 10, y: 10))
        XCTAssertEqual(outside.alphaComponent, 0.34, accuracy: 0.01)
        mask.area = CGRect(x: 2, y: 2, width: 44, height: 176)
        mask.cacheDisplay(in: mask.bounds, to: bitmap)
        let before = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
        let after = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 10, y: bitmap.pixelsHigh / 2))
        XCTAssertEqual(before.alphaComponent, 0.34, accuracy: 0.01)
        XCTAssertEqual(after.alphaComponent, 0, accuracy: 0.01)
    }

    func testDiscardRemovesOnlyCurrentFragmentsAndFailurePreservesPartialVideo() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = try RecordingFiles(directory: root)
        defer { try? fm.removeItem(at: root) }
        let second = try RecordingFiles(directory: root)
        let old = Data("another recording".utf8)
        try old.write(to: root.appendingPathComponent("previous.mp4"))
        try Data("to discard".utf8).write(to: first.part(1))
        try Data("incomplete".utf8).write(to: second.part(1))
        XCTAssertNil(try first.close(preserve: false))
        XCTAssertFalse(fm.fileExists(atPath: first.stage.path))
        XCTAssertFalse(fm.fileExists(atPath: first.destination.path))
        let recovery = try XCTUnwrap(second.close(preserve: true))
        XCTAssertEqual(try String(contentsOf: recovery.appendingPathComponent(second.part(1).lastPathComponent),
                                  encoding: .utf8), "incomplete")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("previous.mp4")), old)
    }

    @MainActor
    func testPublicationNeverOverwritesAnotherMovie() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Region recording requires macOS 15") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = try RecordingFiles(directory: root)
        defer { try? fm.removeItem(at: root) }
        try Data("old".utf8).write(to: files.destination)
        try Data("new".utf8).write(to: files.part(1))
        do {
            _ = try await files.save([files.part(1)])
            XCTFail("Expected duplicate target failure")
        } catch {
            XCTAssertEqual(try String(contentsOf: files.destination, encoding: .utf8), "old")
            let saved = try XCTUnwrap(files.close(preserve: true))
            let recovered = try XCTUnwrap(fm.contentsOfDirectory(at: saved, includingPropertiesForKeys: nil).first)
            XCTAssertEqual(try String(contentsOf: recovered, encoding: .utf8), "new")
        }
    }

    /// No display capture or screen-recording permission. Generate two solid
    /// color movies with different durations, both starting at timestamp zero.
    @MainActor
    func testJoinedVideoAndGIFKeepEverySegmentAndExistingFiles() async throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Region recording requires macOS 15") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let red = root.appendingPathComponent("red.mp4")
        let blue = root.appendingPathComponent("blue.mp4")
        let movie = root.appendingPathComponent("result.mp4")
        let existing = root.appendingPathComponent("result.gif")
        try Data("existing".utf8).write(to: existing)
        try await Self.makeMovie(red, red: true, count: 6)
        try await Self.makeMovie(blue, red: false, count: 4)
        try await RecordingMedia.join([red, blue], to: movie)
        let duration = try await AVURLAsset(url: movie).load(.duration)
        XCTAssertEqual(duration.seconds, 1, accuracy: 0.03)
        let gif = try await RecordingMedia.exportGIF(movie)
        XCTAssertEqual(try String(contentsOf: existing, encoding: .utf8), "existing")
        XCTAssertEqual(gif.lastPathComponent, "result 2.gif")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(gif as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 10)
        for index in [0, 5, 6, 9] {
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil))
            let color = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 5, y: 5)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(index < 6 ? color.redComponent : color.blueComponent, 0.9)
            let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any])
            let frame = try XCTUnwrap(properties[kCGImagePropertyGIFDictionary] as? [CFString: Any])
            XCTAssertEqual(try XCTUnwrap(frame[kCGImagePropertyGIFDelayTime] as? Double), 0.1, accuracy: 0.01)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 5)
    }

    private static func makeMovie(_ url: URL, red: Bool, count: Int) async throws {
        let writer = try AVAssetWriter(url: url, fileType: .mp4)
        let settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264,
                                       AVVideoWidthKey: 96, AVVideoHeightKey: 64]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                          sourcePixelBufferAttributes: nil)
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        var pixelBuffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 96, 64, kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
        let buffer = try XCTUnwrap(pixelBuffer)
        CVPixelBufferLockBaseAddress(buffer, [])
        let pixels = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt32.self))
        pixels.initialize(repeating: red ? 0xFFFF0000 : 0xFF0000FF, count: CVPixelBufferGetBytesPerRow(buffer) * 64 / 4)
        CVPixelBufferUnlockBaseAddress(buffer, [])
        for index in 0..<count {
            for _ in 0..<200 where !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: 10)) else {
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
        }
        writer.endSession(atSourceTime: CMTime(value: Int64(count), timescale: 10))
        input.markAsFinished()
        await writer.finishWriting()
        if let error = writer.error { throw error }
    }
}
