import AppKit
import XCTest
@testable import MacMouseApp

final class LaunchEventTests: XCTestCase {
    private func event(_ id: AEEventID, reason: AEKeyword? = nil) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: kCoreEventClass, eventID: id, targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
        )
        if let reason {
            event.setParam(NSAppleEventDescriptor(enumCode: reason), forKeyword: keyAEPropData)
        }
        return event
    }

    func testLoginDoesNotOpenSettingsEvenWhenAlreadyRunning() {
        for id in [kAEOpenApplication, kAEReopenApplication] {
            XCTAssertTrue(MacMouseAppDelegate.isBackgroundLaunch(event(id, reason: keyAELaunchedAsLogInItem)))
        }
    }

    func testUserCanStillOpenAndReopenSettings() {
        XCTAssertFalse(MacMouseAppDelegate.isBackgroundLaunch(nil))
        XCTAssertFalse(MacMouseAppDelegate.isBackgroundLaunch(event(kAEOpenApplication)))
        XCTAssertFalse(MacMouseAppDelegate.isBackgroundLaunch(event(kAEReopenApplication)))
    }

    func testOnlySupportedLaunchReasonsAreSilent() {
        XCTAssertTrue(MacMouseAppDelegate.isBackgroundLaunch(event(kAEOpenApplication, reason: keyAELaunchedAsServiceItem)))
        XCTAssertFalse(MacMouseAppDelegate.isBackgroundLaunch(event(kAEOpenApplication, reason: keyDirectObject)))
        XCTAssertFalse(MacMouseAppDelegate.isBackgroundLaunch(event(kAEOpenDocuments, reason: keyAELaunchedAsLogInItem)))
    }
}
