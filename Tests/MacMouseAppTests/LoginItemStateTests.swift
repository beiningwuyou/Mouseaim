import ServiceManagement
import XCTest
@testable import MacMouseApp

final class LoginItemStateTests: XCTestCase {
    func testEnabledAndDisabledFollowOnlySystemState() {
        var status = SMAppService.Status.notRegistered
        var requests: [Bool] = []
        func request(_ enabled: Bool) -> LoginItemState {
            LoginItemState.request(enabled, readStatus: { status }) {
                requests.append($0)
                status = $0 ? .enabled : .notRegistered
            }
        }
        XCTAssertFalse(request(false).isEnabled)
        XCTAssertTrue(request(true).isEnabled)
        XCTAssertFalse(request(true).needsSettings)
        XCTAssertEqual(request(false).status, .notRegistered)
        XCTAssertEqual(requests, [true, false])
    }

    func testMissingRecordIsQuietUntilRegistrationFails() {
        let idle = LoginItemState(status: .notFound)
        XCTAssertFalse(idle.isEnabled)
        XCTAssertFalse(idle.needsSettings)
        XCTAssertNil(idle.guidance)
        let stillMissing = LoginItemState.request(true, readStatus: { .notFound }) { _ in }
        XCTAssertNotNil(stillMissing.failure)
        XCTAssertTrue(stillMissing.needsSettings)
        var state = SMAppService.Status.enabled
        let disabled = LoginItemState.request(false, readStatus: { state }) { _ in state = .notFound }
        XCTAssertFalse(disabled.isEnabled)
        XCTAssertNil(disabled.failure)
    }

    func testRevokedApprovalNeverRegistersAgain() {
        let result = LoginItemState.request(true, readStatus: { .requiresApproval }) { _ in
            XCTFail("A revoked login item can only be approved in System Settings")
        }
        XCTAssertTrue(result.needsSettings)
        XCTAssertFalse(result.isEnabled)
        XCTAssertNotNil(result.guidance)
    }

    func testPendingApprovalIsNotSuccessOrRegistrationFailure() {
        var status = SMAppService.Status.notRegistered
        let result = LoginItemState.request(true, readStatus: { status }) { _ in
            status = .requiresApproval
        }
        XCTAssertTrue(result.needsSettings)
        XCTAssertFalse(result.isEnabled)
        XCTAssertNil(result.failure)
    }

    func testNotFoundWithUnspecifiedErrorDoesNotAssumePathOrSignature() {
        let result = LoginItemState.request(true, readStatus: { .notFound }) { _ in
            throw NSError(domain: "Probe", code: 3, userInfo: [NSLocalizedDescriptionKey: "注册被拒绝"])
        }
        XCTAssertEqual(result.status, .notFound)
        XCTAssertTrue(result.guidance?.contains("旧版") == true)
        XCTAssertTrue(result.failure?.contains("注册被拒绝") == true)
        XCTAssertTrue(result.failure?.contains("Probe 3") == true)
        XCTAssertFalse(result.failure?.contains("签名") == true)
        XCTAssertFalse(result.failure?.contains("固定位置") == true)
        XCTAssertNil(LoginItemState(status: .enabled).failure)
    }

    func testSignatureErrorIsSpecificToServiceManagement() throws {
        guard #available(macOS 15, *) else { throw XCTSkip("Requires SMAppServiceErrorDomain") }
        let result = LoginItemState.request(true, readStatus: { .notRegistered }) { _ in
            throw NSError(domain: SMAppServiceErrorDomain, code: Int(kSMErrorInvalidSignature))
        }
        XCTAssertTrue(result.failure?.contains("签名") == true)
        XCTAssertTrue(result.needsSettings)
    }

    func testFailedDisableStillShowsEnabledAndLateSuccessOverridesError() {
        let result = LoginItemState.request(false, readStatus: { .enabled }) { _ in }
        XCTAssertTrue(result.isEnabled)
        XCTAssertNotNil(result.failure)

        var status = SMAppService.Status.notRegistered
        let late = LoginItemState.request(true, readStatus: { status }) { _ in
            status = .enabled
            throw NSError(domain: "Probe", code: 12)
        }
        XCTAssertTrue(late.isEnabled)
        XCTAssertNil(late.failure)
    }
}
