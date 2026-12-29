import Foundation
import ImageIO
import MacMouseCore
import UniformTypeIdentifiers
import XCTest
@testable import MacMouseApp

@MainActor
final class BasketPreviewContentTests: XCTestCase {
    private struct Fixture {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)

        init() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        }

        func write(_ name: String, _ data: Data) throws -> FileBasket.Item {
            let url = folder.appendingPathComponent(name)
            try data.write(to: url, options: .withoutOverwriting)
            return try XCTUnwrap(FileBasket([url]).items.first)
        }

        func remove() { try? FileManager.default.removeItem(at: folder) }
    }

    func testOriginalExcerptUsesFullParagraphsAndFilePreviewBoundsMultibyteText() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let raw = "  第一行\n第二行 👩🏽‍💻\n" + String(repeating: "原文", count: 80)
        let item = try f.write("文本.txt", Data("另一份文件内容".utf8))
        guard case let .text(shown, cut) = await BasketPreviewContent.load(item, excerpt: raw) else {
            return XCTFail("Missing excerpt")
        }
        XCTAssertEqual(shown, raw)
        XCTAssertFalse(cut)
        let long = String(repeating: "字", count: 3000)
        let document = try f.write("长文.md", Data(long.utf8))
        guard case let .text(prefix, truncated) = await BasketPreviewContent.load(document, excerpt: nil) else {
            return XCTFail("A partial UTF-8 scalar at the read boundary must not discard the preview")
        }
        XCTAssertTrue(truncated)
        XCTAssertFalse(prefix.isEmpty)
        XCTAssertTrue(long.hasPrefix(prefix))
        XCTAssertLessThan(prefix.count, long.count)
    }

    func testImageThumbnailIsDownsampledAndRotatedUsingEXIF() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let context = try XCTUnwrap(CGContext(data: nil, width: 1600, height: 800, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try XCTUnwrap(context.makeImage()), [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let photo = try f.write("旋转.jpg", data as Data)
        guard case .image(let image) = await BasketPreviewContent.load(photo, excerpt: nil) else {
            return XCTFail("Missing image preview")
        }
        XCTAssertLessThanOrEqual(image.height, 800)
        XCTAssertEqual(image.width * 2, image.height)
    }

    func testFoldersAndUnsupportedFilesShowMetadataWithoutTreatingBinaryAsText() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let folder = try XCTUnwrap(FileBasket([f.folder]).items.first)
        let binary = try f.write("二进制.txt", Data([65, 0, 66]))
        let badImage = try f.write("无效.png", Data([0, 1, 2]))
        for item in [folder, binary, badImage] {
            guard case .file(let summary) = await BasketPreviewContent.load(item, excerpt: nil) else {
                return XCTFail("Expected a file description")
            }
            XCTAssertFalse(summary.isEmpty)
        }
    }

    func testNeverPreviewsASymlinkOrAReplacementAtTheSamePath() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let file = try f.write("摘录.txt", Data("原文".utf8))
        let link = f.folder.appendingPathComponent("链接.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file.url)
        let linked = try XCTUnwrap(FileBasket([link]).items.first)
        guard case .unavailable = await BasketPreviewContent.load(linked, excerpt: nil) else {
            return XCTFail("Unexpected symlink preview")
        }
        try FileManager.default.moveItem(at: file.url, to: f.folder.appendingPathComponent("移走.txt"))
        _ = try f.write("摘录.txt", Data("替换后".utf8))
        guard case .unavailable = await BasketPreviewContent.load(file, excerpt: "原文") else {
            return XCTFail("Unexpected stale preview")
        }
    }
}
