import MacMouseCore
import XCTest
@testable import MacMouseApp

final class HIDDeviceMonitorTests: XCTestCase {
    private func pair(_ page: Int, _ usage: Int) -> [String: Int] {
        ["DeviceUsagePage": page, "DeviceUsage": usage]
    }

    private func detected(_ name: String, page: Int, usage: Int, pairs: [[String: Int]] = []) -> Bool {
        let device = DeviceRegistry.classify(productName: name, vendorID: 42, productID: 5, transportRaw: "USB")
        return HIDDeviceMonitor.reportsMouse(device, primaryPage: page, primaryUsage: usage, pairs: pairs)
    }

    func testStandardMouseAndCompositeReceiverWithNonMousePrimaryUsage() {
        let pairs = [pair(1, 6), pair(12, 1), pair(1, 2)]
        XCTAssertTrue(detected("USB Receiver", page: 1, usage: 6, pairs: pairs))
        XCTAssertTrue(detected("USB Receiver", page: 0, usage: 0, pairs: pairs))
        XCTAssertTrue(detected("MX Master 3S", page: 1, usage: 2))
        XCTAssertTrue(detected("", page: 1, usage: 2))
    }

    func testSharedBindingsUseStandardButtonNumbersAndLeaveExtraButtonsAlone() throws {
        let rog = DeviceRegistry.classify(productName: DeviceRegistry.hardwareModel, vendorID: DeviceRegistry.asusVendorID,
                                          productID: DeviceRegistry.harpeAceBluetoothPID, transportRaw: "Bluetooth")
        let receiver = DeviceRegistry.classify(productName: "USB Receiver", vendorID: 42, productID: 5, transportRaw: "USB")
        var config = MacMouseConfiguration.default
        config.keys[.front]?.click = "copy"
        config.keys[.back]?.click = "paste"
        config = config.applyingMousePolicy()
        let finder = AppExecutionContext(bundleIdentifier: "com.apple.finder")
        let point = Point2D(x: 20, y: 20)
        for devices in [[rog], [receiver], [rog, receiver]] {
            let gate = DeviceRegistry.evaluateTapGate(devices: devices, scope: config.preferences.deviceScope)
            let plan = InputListeners.requested(allowTap: true, access: .global, preferences: config.preferences,
                                                devices: gate, hasExternalMouse: true)
            XCTAssertTrue(plan.routesToMouseEngine(.otherMouseDown))
            XCTAssertTrue(plan.routesToMouseEngine(.otherMouseUp))
            let engine = MouseGestureEngine()
            XCTAssertEqual(engine.handleMouseDown(button: .left, at: point, nowMs: 0, config: config, appContext: finder), [.passThrough])
            for (number, action) in [(Int64(3), "paste"), (4, "copy")] {
                let button = try XCTUnwrap(MouseButtonID.from(cgButtonNumber: number))
                XCTAssertEqual(engine.handleMouseDown(button: button, at: point, nowMs: 1, config: config, appContext: finder), [.consume])
                XCTAssertEqual(engine.handleMouseUp(button: button, at: point, config: config, appContext: finder),
                               [.executeAction(actionID: action, context: .finder), .consume])
            }
            XCTAssertNil(MouseButtonID.from(cgButtonNumber: 5))
            XCTAssertNil(MouseButtonID.from(cgButtonNumber: 12))
        }
    }

    func testKeyboardPointerAndOtherPagesDoNotIdentifyMouse() {
        XCTAssertFalse(detected("USB Receiver", page: 1, usage: 6, pairs: [pair(1, 1), pair(12, 2), pair(1, 6)]))
        XCTAssertFalse(detected("Keyboard", page: 1, usage: 6))
        XCTAssertFalse(detected("Wireless Mic Rx", page: 12, usage: 1, pairs: [pair(12, 1), pair(11, 1)]))
        XCTAssertFalse(detected("Receiver", page: 0, usage: 0))
    }

    func testDigitizersCanAlsoReportMouseCompatibility() {
        XCTAssertFalse(detected("Input", page: 1, usage: 2, pairs: [pair(1, 2), pair(1, 1), pair(13, 5)]))
        XCTAssertFalse(detected("Tablet", page: 13, usage: 2, pairs: [pair(1, 2)]))
        XCTAssertFalse(detected("Magic Trackpad", page: 1, usage: 2))
        XCTAssertFalse(detected("USB Touchpad", page: 1, usage: 2))
    }

    func testVerifiedModelFallbackDoesNotAcceptKeyboardOnlyInterface() {
        let name = "ROG HARPE ACE AIM LAB"
        XCTAssertTrue(detected(name, page: 1, usage: 2, pairs: [pair(1, 2), pair(1, 1), pair(1, 6), pair(12, 1)]))
        XCTAssertTrue(detected(name, page: 0, usage: 0))
        XCTAssertTrue(detected(name, page: 0xff00, usage: 1, pairs: [pair(0xff00, 1)]))
        XCTAssertFalse(detected(name, page: 1, usage: 6))
    }
}
