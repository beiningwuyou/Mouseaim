import Foundation
import MacMouseCore
import XCTest
@testable import MacMouseApp

final class AppCaptureTests: XCTestCase {
    @MainActor
    private func withPreview(_ check: (AppState, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suite = "local.macmouse.capture.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let state = AppState(configStore: ConfigStore(baseDirectory: root), allowEventTap: false,
                             startMonitors: false, preferences: defaults)
        defer {
            state.onStatusChanged = nil
            state.afterRecording = nil
            state.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try check(state, root)
    }

    @MainActor
    func testGestureReleasePreferenceRespectsPrivateEditingAndSurvivesSwitchingBack() async throws {
        try withPreview { state, _ in
            let capture = state.eventTapController.regionCapture
            for behavior in [CaptureArchive.AfterCapture.offer, .pin, .review, .offer] {
                state.archive.behavior = behavior
                for immediate in [true, false] {
                    let mode = capture.gestureMode(immediate: immediate)
                    XCTAssertTrue(mode.isGesture)
                    XCTAssertEqual(mode.capturesOnRelease, immediate && behavior != .review)
                }
            }
        }
    }

    @MainActor
    func testNonGestureToolsDoNotGainSnappingOrRecordingOffers() {
        for mode in [RegionCapture.Mode.copy, .record, .ocr, .translate, .fallbackTranslation] {
            XCTAssertFalse(mode.isGesture)
            XCTAssertEqual(mode.capturesOnRelease, mode == .copy)
            XCTAssertNil(mode.recordingOffer(at: CGPoint(x: 280, y: 130)))
        }
    }

    @MainActor
    func testRecordingEndUpdatesIndicatorsBeforeStatusThenRunsCompletionOnce() async throws {
        try withPreview { state, _ in
            let tap = state.eventTapController
            tap.isRecording = true
            tap.regionCapture.isRecording = true
            var events: [String] = []
            state.onStatusChanged = {
                XCTAssertFalse(state.isRecording)
                XCTAssertFalse(tap.isRecording)
                XCTAssertFalse(tap.regionCapture.isRecording)
                events.append("status")
            }
            state.afterRecording = {
                XCTAssertNil(state.afterRecording)
                events.append("finished")
            }

            state.recorder.onChange?()
            state.recorder.onChange?()
            XCTAssertEqual(events, ["status", "finished", "status"])
        }
    }

    @MainActor
    func testControlAndPinChangesRefreshStatusWithoutFinishingRecording() async throws {
        try withPreview { state, _ in
            var updates = 0
            state.onStatusChanged = { updates += 1 }
            state.afterRecording = { XCTFail("Only a recording end should run the completion") }

            state.recorder.controls.onChange?()
            XCTAssertEqual(updates, 1)
            state.screenshotPins.onCountChanged?()
            XCTAssertEqual(updates, 2)
            XCTAssertNotNil(state.afterRecording)
        }
    }

    @MainActor
    func testPendingExitSavesRecordingInHistoryWithoutOfferingActions() async throws {
        try withPreview { state, root in
            let saved = try XCTUnwrap(state.recorder.onSaved)
            let movie = root.appendingPathComponent("capture.mp4")
            state.clipboardHistory.setEnabled(true)
            state.afterRecording = { XCTFail("Exit must wait for the recording to finish") }

            XCTAssertFalse(saved(movie, .zero, false))
            XCTAssertEqual(state.clipboardHistory.results.first?.content, .files([movie]))
            XCTAssertNotNil(state.afterRecording)
        }
    }

    @MainActor
    func testRecorderFollowsChangesToArchiveDirectory() async throws {
        try withPreview { state, root in
            let resolve = try XCTUnwrap(state.recorder.resolveDirectory)
            for name in ["first", "second"] {
                let destination = root.appendingPathComponent(name, isDirectory: true)
                state.archive.setRoot(destination)
                XCTAssertEqual(try resolve(), destination.appendingPathComponent("视频", isDirectory: true))
            }
        }
    }
}
