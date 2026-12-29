import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

final class PrivacyTests: XCTestCase {
    private func temporaryRoot() throws -> URL {
        // Foundation canonicalizes /private/var back to the /var symlink.
        // Keep the fixture on a path accepted by O_NOFOLLOW_ANY.
        let tmp = FileManager.default.temporaryDirectory.path
        let base = tmp.hasPrefix("/var/") ? "/private" + tmp : tmp
        let root = URL(fileURLWithPath: base, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    @MainActor
    func testClipboardPauseExclusionAndSnapshotRemoval() async throws {
        let board = NSPasteboard.withUniqueName()
        var active = "org.example.good"
        let history = ClipboardHistory(pasteboard: board, activeApplication: { active })
        let privacy = PrivacyControls()
        history.privacy = privacy
        defer { history.shutdown(); board.releaseGlobally() }
        var archived: [String] = []
        history.onArchiveText = { archived.append($0) }
        history.setEnabled(true)
        func copy(_ text: String, poll: Bool = true) {
            board.clearContents()
            XCTAssertTrue(board.setString(text, forType: .string))
            if poll { history.recordChanges() }
        }
        copy("first")
        privacy.pause(minutes: 5)
        copy("paused")
        history.recordRecording(URL(fileURLWithPath: "/private/tmp/no-file.mp4"), copied: false)
        history.recordBasketText("paused", change: board.changeCount)
        copy("pending", poll: false)
        privacy.resume()
        history.recordChanges()
        XCTAssertEqual(history.buffer.entries.map(\.content), [.text("first")])
        XCTAssertEqual(archived, ["first"])
        privacy.setExcluded("org.example.secret", scope: .clipboard, enabled: true)
        active = "org.example.secret"
        history.applicationChanged(to: active)
        copy("never")
        copy("quick switch", poll: false)
        active = "org.example.good"
        history.applicationChanged(to: active)
        history.recordChanges()
        XCTAssertEqual(archived, ["first"])
        XCTAssertEqual(history.recentIDs(minutes: 5, now: Date().addingTimeInterval(301)).count, 0)
        let ids = history.recentIDs(minutes: 5)
        copy("newer")
        history.removeHistory(ids: ids)
        XCTAssertEqual(history.buffer.entries.map(\.content), [.text("newer")])
        XCTAssertEqual(archived, ["first", "newer"])
        XCTAssertEqual(board.string(forType: .string), "newer")
        privacy.pause(minutes: 5, now: Date().addingTimeInterval(-301))
        copy("previously paused")
        XCTAssertNil(privacy.pausedUntil)
        XCTAssertEqual(archived, ["first", "newer"])
        copy("resumed")
        XCTAssertEqual(archived, ["first", "newer", "resumed"])
    }

    @MainActor
    func testPausedCopyOfExistingScreenshotStillTracksRedactions() async throws {
        let board = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: board)
        let controls = PrivacyControls()
        history.privacy = controls
        defer { controls.resume(); history.shutdown(); board.releaseGlobally() }
        history.setEnabled(true)
        let image = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        image.setColor(.black, atX: 0, y: 0)
        let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
        let id = UUID()
        XCTAssertTrue(history.copyScreenshot(id: id, png: data))
        let entry = try XCTUnwrap(history.results.first)
        controls.pause(minutes: 5)
        history.copy(entry)
        XCTAssertEqual(history.results.first?.id, entry.id)
        XCTAssertEqual(history.imageID(atChange: board.changeCount), id)
        history.invalidateScreenshot(id: id)
        XCTAssertNil(board.data(forType: .png))
        XCTAssertTrue(history.results.isEmpty)
    }

    @MainActor
    func testLocalPreferencesRemainSeparate() async throws {
        let suite = "privacy-test-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let privacy = PrivacyControls(defaults: defaults)
        privacy.setExcluded("org.example.one", scope: .selection, enabled: true)
        privacy.setExcluded("org.example.two", scope: .clipboard, enabled: true)
        privacy.setDays(7, for: .pictures)
        privacy.setDays(30, for: .movies)
        privacy.pause(minutes: 15)
        let next = PrivacyControls(defaults: defaults)
        XCTAssertNotNil(next.pausedUntil)
        next.resume()
        XCTAssertTrue(next.allows(.clipboard, app: "org.example.one"))
        XCTAssertFalse(next.allows(.clipboard, app: "org.example.two"))
        XCTAssertFalse(next.allows(.selection, app: "org.example.one"))
        XCTAssertFalse(next.allows(.selection, app: nil))
        XCTAssertTrue(next.allows(.selection, app: "org.example.two"))
        XCTAssertEqual(next.days(for: .pictures), 7)
        XCTAssertEqual(next.days(for: .movies), 30)
        XCTAssertEqual(next.days(for: .text), 0)
        privacy.resume()
    }

    @MainActor
    func testSelectionExclusionStopsTheFastOrganizerBeforeAnyRead() async throws {
        let ai = AIWorkspace(directory: try temporaryRoot(), live: false)
        defer { ai.shutdown() }
        let front = NSRunningApplication.current
        ai.privacy.setExcluded(front.bundleIdentifier ?? "org.example.blocked", scope: .selection, enabled: true)
        let session = AISession()
        session.stageOrganizer(ai.organizer, in: ai)
        await withCheckedContinuation { continuation in
            session.readSelection(from: front) { continuation.resume() }
        }
        XCTAssertTrue(session.input.isEmpty)
        XCTAssertFalse(session.running)
        XCTAssertFalse(session.canReplace)
        XCTAssertTrue(session.feedback?.contains("已禁止") == true)
    }

    @MainActor
    func testReviewContainsExactPromptAndNeverSubmitsWithChangedEndpoint() async throws {
        let directory = try temporaryRoot()
        let ai = AIWorkspace(directory: directory, live: false)
        defer { ai.shutdown() }
        let session = AISession()
        let point = AIPoint(id: "codex", name: "Test", path: "/missing", model: "fixture")
        session.editInput("demo")
        var skill = AISkill.defaults[0]
        XCTAssertEqual(skill.sending, .direct)
        skill.sendMode = .confirm
        session.prepare(skill, in: ai, preserveInput: true)
        session.run(using: point)
        XCTAssertEqual(session.review?.model, "fixture")
        XCTAssertEqual(session.review?.prompt, skill.prompt(with: "demo"))
        XCTAssertFalse(session.running)
        session.run(using: point)
        XCTAssertFalse(session.running)
        session.confirmSend()
        XCTAssertNil(session.review)
        XCTAssertFalse(session.running)
        XCTAssertNotNil(session.feedback)
        XCTAssertEqual(session.input, "demo")
        skill.sendMode = .direct
        skill.input = .clipboard
        XCTAssertEqual(skill.sending, .confirm)
        skill.input = .manual
        XCTAssertEqual(skill.sending, .confirm)
        XCTAssertEqual(AISkill().sending, .confirm)
        XCTAssertTrue(ai.update { $0.organizerSendMode = .confirm; $0.skills[0].sendMode = .confirm })
        let reopened = AIWorkspace(directory: directory, live: false)
        defer { reopened.shutdown() }
        XCTAssertEqual(reopened.organizer.sending, .confirm)
        XCTAssertEqual(reopened.settings.skills[0].sending, .confirm)
    }

    func testOnlyOriginalUnchangedFilesCanMoveAndTrashFailureNeverUnlinks() throws {
        let root = try temporaryRoot()
        let fm = FileManager.default
        let folder = root.appendingPathComponent("图片", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("截图 1.png")
        let legacy = folder.appendingPathComponent("截图 2.png")
        let copied = folder.appendingPathComponent("截图 3.png")
        let link = folder.appendingPathComponent("截图 4.png")
        try Data([1, 2, 3]).write(to: file)
        try Data([3, 2, 1]).write(to: legacy)
        ArchiveOwnership.mark(file)
        try fm.copyItem(at: file, to: copied)
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        let usage = ArchiveOwnership.usage(in: root, folder: .pictures)
        XCTAssertEqual(usage.count, 3)
        XCTAssertEqual(usage.bytes, 9)
        XCTAssertEqual(usage.eligible.map(\.url), [file])
        XCTAssertTrue(usage.expired(days: 0).isEmpty)
        XCTAssertTrue(usage.expired(days: 7).isEmpty)
        XCTAssertEqual(usage.expired(days: 1, now: Date().addingTimeInterval(90000)).count, 1)
        var moved: [URL] = []
        XCTAssertEqual(ArchiveOwnership.moveToTrash(usage.eligible) { moved.append($0) }, 1)
        XCTAssertEqual(moved, [file])
        XCTAssertEqual(ArchiveOwnership.moveToTrash(usage.eligible) { _ in throw CocoaError(.fileWriteNoPermission) }, 0)
        XCTAssertTrue(fm.fileExists(atPath: file.path))
        try Data([1]).write(to: file)
        XCTAssertEqual(ArchiveOwnership.moveToTrash(usage.eligible) { _ in XCTFail("modified") }, 0)
        try fm.removeItem(at: file)
        try fm.createSymbolicLink(at: file, withDestinationURL: legacy)
        XCTAssertEqual(ArchiveOwnership.moveToTrash(usage.eligible) { _ in XCTFail("symlink") }, 0)
        let fakeRoot = root.appendingPathComponent("link", isDirectory: true)
        try fm.createSymbolicLink(at: fakeRoot, withDestinationURL: root)
        XCTAssertTrue(ArchiveOwnership.usage(in: fakeRoot, folder: .pictures).unreadable)
    }

    @MainActor
    func testArchiveUpdatesReceiptsWithoutTouchingLegacyFiles() async throws {
        let root = try temporaryRoot()
        let suite = "privacy-test-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let archive = CaptureArchive(support: root, defaults: defaults)
        archive.setRoot(root)
        archive.saveText("off")
        archive.flush()
        XCTAssertEqual(ArchiveOwnership.usage(in: root, folder: .text).count, 0)
        archive.archiveText = true
        archive.saveText("on")
        let id = UUID()
        archive.save(Data([1]), id: id)
        archive.flush()
        let initial = ArchiveOwnership.usage(in: root, folder: .pictures)
        archive.save(Data([1, 2, 3]), id: id)
        archive.flush()
        XCTAssertEqual(ArchiveOwnership.usage(in: root, folder: .text).eligible.count, 1)
        XCTAssertEqual(ArchiveOwnership.usage(in: root, folder: .pictures).eligible.first?.bytes, 3)
        XCTAssertEqual(ArchiveOwnership.moveToTrash(initial.eligible) { _ in XCTFail("stale revision") }, 0)
    }
}
