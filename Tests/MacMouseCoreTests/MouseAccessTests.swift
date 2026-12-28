import XCTest
@testable import MacMouseCore

final class MouseAccessTests: XCTestCase {
    func testLegacyAndScopedAuthorization() {
        XCTAssertEqual(MouseAccess(trusted: true, allApplications: nil), .global)
        XCTAssertEqual(MouseAccess(trusted: false, allApplications: nil), .missing)
        XCTAssertEqual(MouseAccess(trusted: true, allApplications: false), .limited)
        XCTAssertEqual(MouseAccess(trusted: false, allApplications: false), .missing)
        XCTAssertEqual(MouseAccess(trusted: true, allApplications: true), .global)
    }

    private func status(_ permission: MouseAccess, _ listening: Bool,
                        gate: DeviceTapGateDecision = .allow(warning: nil)) -> EventTapStatus {
        .evaluate(allowTap: true, enabled: true, access: permission, devices: gate, listening: listening)
    }

    func testGrantThenInstallationFailureRetryAndRevocation() {
        XCTAssertEqual(status(.missing, false), .permissionMissing)
        XCTAssertEqual(status(.limited, false), .limitedAccess)
        XCTAssertEqual(status(.global, false), .tapUnavailable)
        XCTAssertTrue(status(.global, true).isRunning)
        XCTAssertEqual(status(.limited, true), .limitedAccess)
        XCTAssertEqual(status(.missing, true), .permissionMissing)
    }

    func testHardwareAndPreviewHaveTheirOwnStates() {
        XCTAssertEqual(status(.global, true, gate: .blockDisconnected(reason:"offline")), .deviceDisconnected(reason:"offline"))
        XCTAssertEqual(status(.global, false, gate: .blockAmbiguousMultipleMice(reason:"two")), .ambiguousDevicesPaused(reason:"two"))
        for (preview, enabled) in [(false, false), (true, true)] {
            let state = EventTapStatus.evaluate(allowTap: !preview, enabled: enabled, access: .global,
                                               devices: .allow(warning:nil), listening:true)
            guard case .inactive = state else { return XCTFail("Disabled and preview modes must never intercept input") }
        }
    }
}
