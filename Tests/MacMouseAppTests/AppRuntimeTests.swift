import Foundation
import MacMouseCore
import XCTest
@testable import MacMouseApp

final class AppRuntimeTests: XCTestCase {
    @MainActor
    private func withPreview(_ check: (AppState) -> Void) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let state = AppState(configStore: ConfigStore(baseDirectory: root), allowEventTap: false, startMonitors: false)
        defer {
            state.shutdown()
            state.onStatusChanged = nil
            try? FileManager.default.removeItem(at: root)
        }
        check(state)
    }

    @MainActor
    func testAccessChangesReachObserversWithoutStartingListeners() async {
        withPreview { state in
            var observed: [MouseAccess] = []
            state.onStatusChanged = { observed.append(state.mouseAccess) }
            state.eventTapController.onAccessChanged?(.limited)
            XCTAssertFalse(state.isAccessibilityTrusted)
            state.eventTapController.onAccessChanged?(.global)
            XCTAssertTrue(state.isAccessibilityTrusted)
            state.eventTapController.onAccessChanged?(.missing)
            XCTAssertFalse(state.isAccessibilityTrusted)
            XCTAssertEqual(observed, [.limited, .global, .missing])
            XCTAssertFalse(state.eventTapController.tapIsLive)
            XCTAssertFalse(state.eventTapController.trackpadIsLive)
        }
    }

    @MainActor
    func testDeviceChangesUpdatePreferredMouseAndEligibilityBeforeNotification() async {
        withPreview { state in
            state.config.preferences.deviceScope = .harpeAceOnly
            let mouse = DetectedMouseDevice(id: "test", productName: "Harpe Ace", vendorID: 1,
                                            productID: 2, transport: .usb, isHarpeAce: true)
            var eligible: [Bool] = []
            state.onStatusChanged = { eligible.append(state.deviceGateDecision.allowsTap) }
            state.hidMonitor.onDevicesChanged?([mouse])
            XCTAssertEqual(state.primaryDevice, mouse)
            XCTAssertEqual(eligible.last, true)
            state.hidMonitor.onDevicesChanged?([])
            XCTAssertNil(state.primaryDevice)
            XCTAssertEqual(eligible.last, false)
        }
    }

    @MainActor
    func testListenerNotificationsReachMenuEvenWhenMouseStatusRepeats() async {
        var observed: [EventTapStatus] = []
        withPreview { state in
            state.onStatusChanged = { observed.append(state.eventTapStatus) }
            state.eventTapController.onStatusChanged?(.tapUnavailable)
            state.eventTapController.onStatusChanged?(.tapUnavailable)
            XCTAssertEqual(state.enhancementSummary, "鼠标监听未启动")
        }
        XCTAssertEqual(observed, [.tapUnavailable, .tapUnavailable, .inactive(reason: "应用已退出")])
    }

    @MainActor
    func testFinderRecoveryRequiresAnEnabledExtensionAndGlobalEnhancement() async {
        withPreview { state in
            state.finderSyncBundlePresent = true
            state.isFinderSyncEnabled = false
            XCTAssertFalse(state.canReconnectFinder)
            XCTAssertEqual(state.finderExtensionSummary, "未启用")
            state.isFinderSyncEnabled = true
            XCTAssertTrue(state.finderNeedsReconnect)
            XCTAssertEqual(state.finderExtensionSummary, "已启用，尚未连接")
            state.toggleMousePause()
            XCTAssertTrue(state.canReconnectFinder)
            state.config.preferences.enabled = false
            XCTAssertFalse(state.finderNeedsReconnect)
            XCTAssertEqual(state.finderExtensionSummary, "菜单已暂停")
        }
    }
}
