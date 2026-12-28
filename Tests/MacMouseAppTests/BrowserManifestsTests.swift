import Foundation
import MacMouseCore
import XCTest
@testable import MacMouseApp

/// All calls target synthetic directory trees. No browser or AX access.
final class BrowserManifestsTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        // Foundation collapses /private/var back to /var. Resolve only the
        // trusted test parent here so O_NOFOLLOW_ANY stays active in the scan.
        let base = try XCTUnwrap(realpath(fm.temporaryDirectory.path, nil))
        defer { free(base) }
        root = URL(fileURLWithPath: String(cString: base)).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: root)
    }

    private func add(_ id: String, _ manifest: String, version: String = "1.0_0") throws -> URL {
        let path = "Default/Extensions/\(String(repeating: id, count: 32))/\(version)"
        let package = root.appendingPathComponent(path)
        try fm.createDirectory(at: package, withIntermediateDirectories: true)
        try Data(manifest.utf8).write(to: package.appendingPathComponent("manifest.json"))
        return package
    }

    private func locale(_ code: String, in package: URL, name: String) throws {
        let folder = package.appendingPathComponent("_locales/\(code)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: ["CLIPPERname": ["message": name]])
        try data.write(to: folder.appendingPathComponent("messages.json"))
    }

    private let localized = #"{"manifest_version":3,"action":{},"name":"__MSG_clipperName__","default_locale":"en"}"#
    private let clipper = #"{"manifest_version":3,"action":{},"name":"Web Clipper"}"#

    func testLatestNumericVersionWithButtonIsDeduplicatedAndProfileAmbiguityFailsClosed() throws {
        _ = try add("a", #"{"manifest_version":3,"action":{},"name":"Old"}"#, version: "1.9_0")
        _ = try add("a", clipper, version: "1.10_0")
        _ = try add("b", clipper)
        _ = try add("c", #"{"manifest_version":2,"browser_action":{},"name":"Save"}"#)
        _ = try add("d", #"{"manifest_version":2,"page_action":{},"name":"Clip"}"#)
        XCTAssertEqual(BrowserManifests.scan(root: root, languages: ["en"]).map(\.name), ["Clip", "Save", "Web Clipper"])
        try fm.createDirectory(at: root.appendingPathComponent("Profile 1"), withIntermediateDirectories: false)
        XCTAssertTrue(BrowserManifests.scan(root: root, languages: ["en"]).isEmpty)
    }

    func testLocalizedNamesRespectSystemLanguageRegionAndDefault() throws {
        let package = try add("a", localized)
        try locale("en", in: package, name: "Web Clipper")
        try locale("zh_CN", in: package, name: "简存")
        try locale("zh_TW", in: package, name: "剪藏")
        try locale("pt_BR", in: package, name: "Salvar")
        for (preferred, expected) in [("zh-Hans-CN", "简存"), ("zh-Hant-HK", "剪藏"),
                                      ("pt-BR", "Salvar"), ("es", "Web Clipper")] {
            XCTAssertEqual(BrowserManifests.scan(root: root, languages: [preferred]), [BrowserTool(expected)])
        }
    }

    func testNonActionsUntrustedNamesAndNonExtensionDirectoriesAreIgnored() throws {
        _ = try add("a", #"{"manifest_version":3,"name":"Invisible"}"#)
        _ = try add("b", #"{"manifest_version":3,"name":"Theme","theme":{},"action":{}}"#)
        _ = try add("c", #"{"manifest_version":3,"name":"https://untrusted.invalid","action":{}}"#)
        _ = try add("d", #"{"manifest_version":3,"name":"Untrusted\ntext","action":{}}"#)
        _ = try add("e", #"{"manifest_version":3,"name":"bad","action":1}"#)
        _ = try add("f", #"{"manifest_version":3,"name":"__MSG_clipperName__","action":{},"default_locale":"../en"}"#)
        _ = try add("g", clipper, version: "archive")
        _ = try add("z", clipper)
        _ = try add("h", "not json")
        let huge = try add("i", clipper)
        try Data((clipper + String(repeating: " ", count: 262_144)).utf8)
            .write(to: huge.appendingPathComponent("manifest.json"))
        XCTAssertTrue(BrowserManifests.scan(root: root, languages: ["en"]).isEmpty)
    }

    func testNeverFollowLinkedDirectoriesManifestsLocalesOrPipes() throws {
        let hidden = root.appendingPathComponent("outside")
        try fm.createDirectory(at: hidden, withIntermediateDirectories: false)
        let file = hidden.appendingPathComponent("manifest.json")
        try Data(clipper.utf8).write(to: file)
        let a = try add("a", clipper)
        try fm.removeItem(at: a)
        try fm.createSymbolicLink(at: a, withDestinationURL: hidden)
        let b = try add("b", clipper).appendingPathComponent("manifest.json")
        try fm.removeItem(at: b)
        try fm.createSymbolicLink(at: b, withDestinationURL: file)
        let c = try add("c", localized)
        try locale("en", in: hidden, name: "Linked")
        try fm.createSymbolicLink(at: c.appendingPathComponent("_locales"),
                                  withDestinationURL: hidden.appendingPathComponent("_locales"))
        let d = try add("d", clipper).appendingPathComponent("manifest.json")
        try fm.removeItem(at: d)
        try fm.linkItem(at: file, to: d)
        let e = try add("e", clipper).appendingPathComponent("manifest.json")
        try fm.removeItem(at: e)
        XCTAssertEqual(mkfifo(e.path, 0o600), 0)
        XCTAssertTrue(BrowserManifests.scan(root: root, languages: ["en"]).isEmpty)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), clipper)
    }
}
