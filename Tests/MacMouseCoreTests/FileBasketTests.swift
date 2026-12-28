import Darwin
import Foundation
import XCTest
@testable import MacMouseCore

final class FileBasketTests: XCTestCase {
    private let fm = FileManager.default
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("MacMouse-BasketTests-\(UUID())", isDirectory: true)

    override func setUpWithError() throws {
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try fm.removeItem(at: directory)
    }

    private func file(_ name: String, content: String = "original") throws -> URL {
        let url = directory.appendingPathComponent(name)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url, options: .withoutOverwriting)
        return url
    }

    func testBasketTextPreservesSingleFileVerbatim() throws {
        let content = "\u{feff}\t中文 😀 \r\n\n"
        let url = try file("文档.md", content: content)
        XCTAssertEqual(try BasketText.combined(FileBasket([url]).items), content)
        let empty = try file("empty.txt", content: "")
        XCTAssertEqual(try BasketText.combined(FileBasket([empty]).items), "")
        XCTAssertThrowsError(try BasketText.combined([]))
    }

    func testBasketTextUsesFullPathsForDuplicateNamesInCollectionOrder() throws {
        let b = try file("项目 B/代码.swift", content: "let b = 2")
        let a = try file("项目 A/代码.swift", content: "let a = 1\n")
        let text = try BasketText.combined(FileBasket([b, a, b]).items)
        XCTAssertEqual(text, "--- \(b.path) ---\nlet b = 2\n\n--- \(a.path) ---\nlet a = 1\n")
        let ambiguous = try file("a\nb.txt")
        XCTAssertThrowsError(try BasketText.combined(FileBasket([a, ambiguous]).items))
    }

    func testBasketTextRejectsEntireMixedBatch() throws {
        let text = try file("ok.md")
        let link = directory.appendingPathComponent("link.txt")
        try fm.createSymbolicLink(at: link, withDestinationURL: text)
        let binary = try file("binary.txt", content: "A\u{0}B")
        let invalid = try file("invalid.txt")
        try Data([0xff, 0xfe]).write(to: invalid)
        for bad in [directory, link, binary, invalid] {
            let basket = FileBasket([text, bad])
            XCTAssertEqual(basket.items.count, 2)
            XCTAssertThrowsError(try BasketText.combined(basket.items))
        }
    }

    func testBasketTextRejectsMissingAndReplacedItems() throws {
        let url = try file("original.txt")
        let basket = FileBasket([url])
        try fm.moveItem(at: url, to: directory.appendingPathComponent("renamed.txt"))
        XCTAssertThrowsError(try BasketText.combined(basket.items))
        _ = try file("original.txt", content: "replacement")
        XCTAssertThrowsError(try BasketText.combined(basket.items))
        try fm.removeItem(at: url)
        XCTAssertEqual(mkfifo(url.path, 0o600), 0)
        XCTAssertThrowsError(try BasketText.combined(basket.items))
    }

    func testBasketTextBoundsIndividualFilesAndTotalIncludingHeaders() throws {
        let content = String(repeating: "x", count: 2 * 1024 * 1024)
        let oversized = try file("large.txt", content: content + "x")
        XCTAssertThrowsError(try BasketText.combined(FileBasket([oversized]).items))
        let urls = try (0..<4).map { try file("\($0).txt", content: content) }
        XCTAssertEqual(try BasketText.combined(FileBasket([urls[0]]).items), content)
        XCTAssertThrowsError(try BasketText.combined(FileBasket(urls).items)) { error in
            XCTAssertTrue(error.localizedDescription.contains("8 MB"))
        }
    }

    func testOrderDeduplicationAndClearOnlyForgetReferences() throws {
        let first = try file("项目 A/笔记.md")
        let second = try file("项目 B/笔记.md")
        var basket = FileBasket([first, second])
        XCTAssertEqual(basket.add([first, first]), 0)
        XCTAssertEqual(basket.add([URL(string: "https://example.invalid/file")!,
                                   directory.appendingPathComponent("missing"),
                                   URL(fileURLWithPath: "/")]), 3)
        XCTAssertEqual(basket.urls, [first, second])
        basket.remove(basket.items[0])
        XCTAssertEqual(basket.urls, [second])
        basket.clear()
        XCTAssertTrue(basket.items.isEmpty)
        for url in [first, second] {
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "original")
        }
    }

    func testSourceLabelsOnlyShowDistinguishingFoldersForDuplicateNames() throws {
        let a = try file("A/附件/照片.jpg")
        let b = try file("B/附件/照片.jpg")
        let c = try file("A/附件/笔记.txt")
        var basket = FileBasket([a, b, c])
        XCTAssertEqual(basket.sourceLabels, [basket.items[0].id: "A/附件", basket.items[1].id: "B/附件"])
        basket.remove(basket.items[0])
        XCTAssertTrue(basket.sourceLabels.isEmpty)
    }

    func testReplacedFileMustBeExplicitlyAddedAgain() throws {
        let url = try file("example.txt")
        var basket = FileBasket([url])
        try fm.moveItem(at: url, to: directory.appendingPathComponent("moved.txt"))
        _ = try file("example.txt", content: "replacement")
        XCTAssertFalse(basket.items[0].isAvailable)
        basket.add([url])
        XCTAssertEqual(basket.items.count, 1)
        XCTAssertTrue(basket.items[0].isAvailable)
    }

    func testMovesAndUndoUpdateChildrenButNotSimilarlyNamedSiblings() throws {
        let child = try file("one/child.txt")
        let sibling = try file("one-other/child.txt")
        let parent = child.deletingLastPathComponent()
        let renamed = directory.appendingPathComponent("two", isDirectory: true)
        var basket = FileBasket([parent, child, sibling])
        try fm.moveItem(at: parent, to: renamed)
        basket.updateAfterMove([parent: renamed])
        XCTAssertEqual(basket.urls, [renamed, renamed.appendingPathComponent("child.txt"), sibling])
        XCTAssertTrue(basket.items.allSatisfy(\.isAvailable))
        try fm.moveItem(at: renamed, to: parent)
        basket.updateAfterMove([renamed: parent])
        XCTAssertEqual(basket.urls, [parent, child, sibling])
    }

    func testTemporaryFilesArePrivateAndDoNotDeleteMovedAttachmentsOrReplacements() throws {
        var attachment: FileBasketAttachment? = try FileBasketAttachment(text: "文字")
        let scratch = try XCTUnwrap(attachment?.url)
        let folder = scratch.deletingLastPathComponent()
        defer { try? fm.removeItem(at: folder) }
        let attrs = try fm.attributesOfItem(atPath: folder.path)
        XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o700)
        let destination = directory.appendingPathComponent("saved.txt")
        try fm.moveItem(at: scratch, to: destination)
        try Data("other".utf8).write(to: scratch, options: .withoutOverwriting)
        attachment = nil
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "文字")
        XCTAssertEqual(try String(contentsOf: scratch, encoding: .utf8), "other")
    }

    func testImageTypePreservedAndSessionCleanup() throws {
        let image = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        var attachment: FileBasketAttachment? = try FileBasketAttachment(image: image)
        let url = try XCTUnwrap(attachment?.url)
        XCTAssertEqual(url.pathExtension, "png")
        XCTAssertEqual(try Data(contentsOf: url), image)
        attachment = nil
        XCTAssertFalse(fm.fileExists(atPath: url.deletingLastPathComponent().path))
        XCTAssertThrowsError(try FileBasketAttachment(image: Data("unsupported".utf8)))
    }

    func testFolderShareKeepsOrderCompressesIndividuallyAndCleansTemporaryZIPs() throws {
        let first = try file("A/资料/需求.md", content: "选中段落")
        let second = try file("B/资料/图片.png")
        let existing = try file("资料.zip")
        let text = try file("普通.txt")
        let originals = [first.deletingLastPathComponent(), existing, text, second.deletingLastPathComponent()]
        let basket = FileBasket(originals)
        var share: FileBasketShare? = try FileBasketShare(items: basket.items)
        let urls = try XCTUnwrap(share?.urls)
        XCTAssertEqual(urls.map(\.lastPathComponent), ["资料 2.zip", "资料.zip", "普通.txt", "资料 3.zip"])
        XCTAssertEqual(urls[1], existing)
        XCTAssertEqual(urls[2], text)
        XCTAssertEqual(share?.archives.map(\.url), [urls[0], urls[3]])
        for url in [urls[0], urls[3]] {
            let attrs = try fm.attributesOfItem(atPath: url.deletingLastPathComponent().path)
            XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o700)
            XCTAssertTrue(try Data(contentsOf: url).starts(with: [0x50, 0x4b]))
        }
        let extract = directory.appendingPathComponent("解压", isDirectory: true)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", urls[0].path, extract.path]
        try unzip.run()
        unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0)
        XCTAssertEqual(try String(contentsOf: extract.appendingPathComponent("资料/需求.md"),
                                  encoding: .utf8), "选中段落")
        share = nil
        XCTAssertFalse(fm.fileExists(atPath: urls[0].path))
        XCTAssertFalse(fm.fileExists(atPath: urls[3].path))
        XCTAssertEqual(basket.urls, originals)
        XCTAssertTrue(basket.items.allSatisfy(\.isAvailable))
    }

    func testShareDoesNotForwardRemovedOrReplacedFolderOrPartialResults() throws {
        let child = try file("文件夹/原件.txt")
        let folder = child.deletingLastPathComponent()
        let text = try file("保留.txt")
        let basket = FileBasket([text, folder])
        try fm.moveItem(at: folder, to: directory.appendingPathComponent("移走"))
        _ = try file("文件夹/替换.txt")
        XCTAssertThrowsError(try FileBasketShare(items: basket.items))
        XCTAssertThrowsError(try FileBasketShare(items: []))
        let share = try FileBasketShare(items: [basket.items[0]])
        XCTAssertEqual(share.urls, [text])
        XCTAssertTrue(share.archives.isEmpty)
    }

    func testZIPUsesOnlyRelativeNamesAndNumbersCollisionsWithoutChangingOriginals() throws {
        let first = try file("A/notes.txt", content: "a")
        let second = try file("B/notes.txt", content: "b")
        let special = try file("C/-option name.txt", content: "c")
        let nested = try file("D/subdirectory/child.txt", content: "d")
        let zip = directory.appendingPathComponent("basket.zip")
        let sources = [first, second, special, nested.deletingLastPathComponent()]
        try FileBasketArchive.create(sources, at: zip)
        let extract = directory.appendingPathComponent("Extracted", isDirectory: true)
        try fm.createDirectory(at: extract, withIntermediateDirectories: false)
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", zip.path, extract.path]
        try unzip.run()
        unzip.waitUntilExit()
        XCTAssertEqual(unzip.terminationStatus, 0)
        for (name, value) in [("notes.txt", "a"), ("notes 2.txt", "b"),
                              ("-option name.txt", "c"), ("subdirectory/child.txt", "d")] {
            XCTAssertEqual(try String(contentsOf: extract.appendingPathComponent(name), encoding: .utf8), value)
        }
        XCTAssertTrue(sources.allSatisfy { fm.fileExists(atPath: $0.path) })
    }

    func testZIPDoesNotOverwriteOrIncludeItself() throws {
        let zip = try file("existing.zip")
        let file = try file("folder/file.txt")
        XCTAssertThrowsError(try FileBasketArchive.create([file], at: zip))
        XCTAssertEqual(try String(contentsOf: zip, encoding: .utf8), "original")
        XCTAssertThrowsError(try FileBasketArchive.create([directory], at: directory.appendingPathComponent("nested.zip")))
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: directory.path).contains { $0.hasPrefix(".macmouse-") })
    }
}
