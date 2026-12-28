import AppKit
import XCTest
@testable import MacMouseApp

/// No automation request is sent. A local responder decodes the actual events
/// and writes only disposable fixtures, never reading the user's photo library.
final class PhotosBasketSelectionTests: XCTestCase {
    typealias Descriptor = NSAppleEventDescriptor

    private func selection(_ ids: [String]) throws -> Descriptor {
        let list = Descriptor.list()
        for id in ids {
            let record = Descriptor.record()
            record.setDescriptor(.init(typeCode: 0x49506d69), forKeyword: AEKeyword(keyAEDesiredClass))
            record.setDescriptor(.init(enumCode: OSType(formUniqueID)), forKeyword: AEKeyword(keyAEKeyForm))
            record.setDescriptor(.init(string: id), forKeyword: AEKeyword(keyAEKeyData))
            record.setDescriptor(.null(), forKeyword: AEKeyword(keyAEContainer))
            let object = try XCTUnwrap(record.coerce(toDescriptorType: DescType(typeObjectSpecifier)))
            list.insert(object, at: list.numberOfItems + 1)
        }
        return list
    }

    func testExportsRenderedVersionsInSelectionOrder() throws {
        let list = try selection(["B", "A"])
        let client = PhotosEvents(pid: getpid()) { event, _ in
            let target = try XCTUnwrap(event.attributeDescriptor(forKeyword: AEKeyword(keyAddressAttr)))
            XCTAssertEqual(target.descriptorType, DescType(typeKernelProcessID))
            let value = try XCTUnwrap(event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)))
            let reply = Descriptor.record()
            if event.eventID == kAEGetData {
                let property = value.forKeyword(AEKeyword(keyAEKeyData))?.typeCodeValue
                if property == 0x73656c63 {
                    reply.setParam(list, forKeyword: AEKeyword(keyDirectObject))
                } else {
                    XCTAssertEqual(property, OSType(pID))
                    let object = try XCTUnwrap(value.forKeyword(AEKeyword(keyAEContainer)))
                    let id = try XCTUnwrap(object.forKeyword(AEKeyword(keyAEKeyData)))
                    reply.setParam(id, forKeyword: AEKeyword(keyDirectObject))
                }
            } else {
                XCTAssertEqual(event.eventClass, 0x49505853)
                XCTAssertEqual(event.eventID, 0x6578706f)
                XCTAssertEqual(event.paramDescriptor(forKeyword: 0x75734d41)?.booleanValue, false)
                XCTAssertEqual(value.numberOfItems, 1)
                let id = try XCTUnwrap(value.atIndex(1)?.forKeyword(AEKeyword(keyAEKeyData))?.stringValue)
                let dir = try XCTUnwrap(event.paramDescriptor(forKeyword: 0x696e7368)?.fileURLValue)
                try Data(id.utf8).write(to: dir.appendingPathComponent("same.jpg"))
            }
            return reply
        }
        var validations = 0
        let files = try client.exports { validations += 1 }
        XCTAssertEqual(validations, 2)
        XCTAssertEqual(files.map(\.version.assetID), ["B", "A"])
        XCTAssertEqual(Set(files.map(\.item.url)).count, 2)
        XCTAssertEqual(try files.map { try Data(contentsOf: $0.item.url) }, [Data("B".utf8), Data("A".utf8)])
    }

    func testSelectionChangedWhileReadingAbortsBeforeExport() throws {
        let list = try selection(["A"])
        var sent = 0
        let client = PhotosEvents(pid: getpid()) { _, _ in
            sent += 1
            let reply = Descriptor.record()
            reply.setParam(list, forKeyword: AEKeyword(keyDirectObject))
            return reply
        }
        XCTAssertThrowsError(try client.exports {
            if sent > 0 { throw CancellationError() }
        })
        XCTAssertEqual(sent, 1)
    }

    func testAmbiguousExportIsNotCollectedAndScratchIsCleaned() throws {
        var scratch: URL?
        XCTAssertThrowsError(try PhotoExport(assetID: "photo") { directory in
            scratch = directory
            try Data([1]).write(to: directory.appendingPathComponent("photo.jpg"))
            try Data([2]).write(to: directory.appendingPathComponent("sidecar.xmp"))
        })
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(scratch).path))
    }

    @MainActor
    func testRepeatedVersionsReusePathsAndCleanupDoesNotFollowMovesOrReplacements() async throws {
        let fm = FileManager.default
        let cache = PhotosBasketSelection()
        func file(_ id: String, _ version: String) throws -> URL {
            let export = try PhotoExport(assetID: id) { directory in
                try Data(version.utf8).write(to: directory.appendingPathComponent("same.jpg"))
            }
            return try XCTUnwrap(cache.retainVersions([export]).first)
        }
        let first = try file("asset", "one")
        XCTAssertEqual(first, try file("asset", "one"))
        let edit = try file("asset", "two")
        XCTAssertNotEqual(first, edit)
        let another = try file("different", "one")
        XCTAssertNotEqual(first, another)
        let basket = FileBasketController(previewURLs: [first, another], showWindows: false)
        let labels = basket.contents.sourceLabels
        XCTAssertEqual(basket.contents.items.compactMap { labels[$0.id] }, ["照片 · 1", "照片 · 2"])
        XCTAssertTrue(basket.contents.items.allSatisfy { basket.isTemporary($0) })
        let moved = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            try? fm.removeItem(at: moved)
            try? fm.removeItem(at: edit.deletingLastPathComponent())
        }
        try fm.moveItem(at: first, to: moved)
        try Data("replacement".utf8).write(to: edit, options: .atomic)
        cache.shutdown()
        XCTAssertEqual(try Data(contentsOf: moved), Data("one".utf8))
        XCTAssertEqual(try Data(contentsOf: edit), Data("replacement".utf8))
        XCTAssertFalse(fm.fileExists(atPath: another.path))
    }
}
