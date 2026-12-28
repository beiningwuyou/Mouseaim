import AppKit
import ApplicationServices
import XCTest
@testable import MacMouseApp

final class FinderBasketSelectionTests: XCTestCase {
    func testSingleReadOnlySelectionEventTargetsGivenProcess() throws {
        // Inspect the event without sending it to Finder or requesting TCC access.
        let event = try FinderBasketSelection.selectionEvent(pid: getpid())
        XCTAssertEqual(event.eventClass, AEEventClass(kAECoreSuite))
        XCTAssertEqual(event.eventID, AEEventID(kAEGetData))
        let target = try XCTUnwrap(event.attributeDescriptor(forKeyword: keyAddressAttr))
        XCTAssertEqual(target.data, NSAppleEventDescriptor(processIdentifier: getpid()).data)
        XCTAssertEqual(event.paramDescriptor(forKeyword: AEKeyword(keyAERequestedType))?.typeCodeValue, 0x616c7374)
        let spec = try XCTUnwrap(event.paramDescriptor(forKeyword: keyDirectObject))
        XCTAssertEqual(spec.descriptorType, DescType(typeObjectSpecifier))
        XCTAssertEqual(spec.forKeyword(AEKeyword(keyAEKeyData))?.typeCodeValue, OSType(pSelection))
        XCTAssertEqual(spec.forKeyword(AEKeyword(keyAEContainer))?.descriptorType, DescType(typeNull))
    }

    func testSelectionPreservesOrderAndSpecialFilenamesInDifferentFolders() throws {
        let urls = ["/tmp/乙/截 图\n#1%.png", "/tmp/甲/截 图\n#1%.png", "/tmp/甲/附件.pdf"]
            .map { URL(fileURLWithPath: $0, isDirectory: false) }
        let list = NSAppleEventDescriptor.list()
        XCTAssertEqual(try FinderBasketSelection.decode(list), [])
        for (index, url) in urls.enumerated() {
            list.insert(.init(fileURL: url), at: index + 1)
        }
        XCTAssertEqual(try FinderBasketSelection.decode(list), urls)
    }

    func testIncompleteSelectionIsRejectedAsAWhole() {
        let list = NSAppleEventDescriptor.list()
        list.insert(.init(fileURL: URL(fileURLWithPath: "/tmp/one", isDirectory: false)), at: 1)
        list.insert(.init(string: "file:///tmp/not-an-alias"), at: 2)
        XCTAssertThrowsError(try FinderBasketSelection.decode(list))
        XCTAssertThrowsError(try FinderBasketSelection.decode(.null()))
        let volume = NSAppleEventDescriptor.list()
        volume.insert(.init(fileURL: URL(fileURLWithPath: "/", isDirectory: true)), at: 1)
        XCTAssertThrowsError(try FinderBasketSelection.decode(volume))
    }

    @MainActor
    func testInvalidTargetDoesNotConsultFinder() async {
        do {
            _ = try await FinderBasketSelection.selectedURLs(frontPID: 0)
            XCTFail("An invalid gesture target cannot be queried.")
        } catch FinderBasketSelection.Failure.changed {
        } catch { XCTFail("Unexpected error \(error)") }
    }
}
