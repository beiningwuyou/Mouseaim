import AppKit
import XCTest
@testable import MacMouseApp

final class RecordingProfileTests: XCTestCase {
    func testProfileCapsAreEvenAndNeverExpandSmallAreas() {
        let small = CGSize(width: 191, height: 101)
        let retina = CGSize(width: 2048, height: 1152)
        for profile in RecordingProfile.allCases {
            XCTAssertEqual(profile.outputSize(points: small, scale: 1), CGSize(width: 190, height: 100))
            XCTAssertEqual(profile.outputSize(points: small, scale: 2), CGSize(width: 382, height: 202))
            XCTAssertEqual(profile.outputSize(points: .zero, scale: 1), .zero)
            XCTAssertEqual(profile.outputSize(points: small, scale: .nan), .zero)
            XCTAssertEqual(profile.fps, profile == .smooth ? 60 : 30)
        }
        XCTAssertEqual(RecordingProfile.smooth.outputSize(points: retina, scale: 2), CGSize(width: 2560, height: 1440))
        XCTAssertEqual(RecordingProfile.detail.outputSize(points: retina, scale: 2), CGSize(width: 4096, height: 2304))
        XCTAssertEqual(RecordingProfile.compact.outputSize(points: retina, scale: 2), CGSize(width: 1920, height: 1080))
        XCTAssertEqual(RecordingProfile.smooth.outputSize(points: CGSize(width: 900, height: 1800), scale: 2),
                       CGSize(width: 800, height: 1600))
    }

    @MainActor
    func testProfilePersistsSeparatelyFromScreenshotPrivacy() throws {
        let suite = "local.macmouse.profile.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let archive = CaptureArchive(support: root, defaults: defaults)
        XCTAssertEqual(archive.recordingProfile, .smooth)
        archive.behavior = .review
        for profile in RecordingProfile.allCases {
            archive.recordingProfile = profile
            let reopened = CaptureArchive(support: root, defaults: defaults)
            XCTAssertEqual(reopened.recordingProfile, profile)
            XCTAssertEqual(reopened.behavior, .review)
        }
        defaults.set("unknown",forKey:"capture.recordingProfile")
        XCTAssertEqual(CaptureArchive(support: root, defaults: defaults).recordingProfile, .smooth)
    }
}
