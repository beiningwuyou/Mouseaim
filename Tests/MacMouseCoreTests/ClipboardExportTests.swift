import Accelerate
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import MacMouseCore

final class ClipboardExportTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("macmouse-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    func testSnapshotTypeMustMatchRequestedFormat() throws {
        let text = ClipboardContent.text("hello")
        let image = ClipboardContent.image(data: Data(), type: "public.png", width: 1, height: 1)
        let files = ClipboardContent.files([directory])
        XCTAssertEqual(try ClipboardExport.resolveFormat(for: text, requested: nil), .txt)
        XCTAssertEqual(try ClipboardExport.resolveFormat(for: image, requested: nil), .png)
        XCTAssertEqual(try ClipboardExport.resolveFormat(for: files, requested: nil), .files)
        XCTAssertThrowsError(try ClipboardExport.resolveFormat(for: text, requested: "png"))
        XCTAssertThrowsError(try ClipboardExport.resolveFormat(for: image, requested: "txt"))
        XCTAssertThrowsError(try ClipboardExport.resolveFormat(for: text, requested: "files"))
        XCTAssertThrowsError(try ClipboardExport.resolveFormat(for: files, requested: "custom"))
        XCTAssertThrowsError(try ClipboardExport.resolveFormat(for: text, requested: "typo"))
        XCTAssertThrowsError(try ClipboardExport.save(files, in: directory, name: "path", format: .txt))
        XCTAssertThrowsError(try ClipboardExport.save(image, in: directory, name: "broken", format: .png))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testTextFilesRetainExactUTF8AndRefuseConflicts() throws {
        let content = "# 文件标题\n\t \r\n✨\n"
        for format: ClipboardExportFormat in [.txt, .md, .html, .custom] {
            let output = try ClipboardExport.save(.text(content), in: directory, name: "笔记.v1",
                                                   format: format, customExtension: ".swift")
            let ext = format == .custom ? "swift" : format.rawValue
            XCTAssertEqual(output.lastPathComponent, "笔记.v1." + ext)
            XCTAssertThrowsError(try ClipboardExport.save(
                .text("different"), in: directory, name: output.lastPathComponent, format: format,
                customExtension: "swift"
            )) { error in
                XCTAssertEqual(error as? FinderFileOperationError, .fileAlreadyExists(output.lastPathComponent))
            }
            XCTAssertEqual(try Data(contentsOf: output), Data(content.utf8))
        }
    }

    func testTraversalAndSymlinkRefused() throws {
        for invalid in ["", ".", "..", "foo/bar", "../../file", "/file", "a:b", "a\0b"] {
            XCTAssertThrowsError(try ClipboardExport.save(.text("x"), in: directory, name: invalid, format: .txt))
        }
        for ext in ["", "..", "x:y", "one/two", "../bad", "a\0b", ".sh/../txt", "txt\njs"] {
            XCTAssertThrowsError(try ClipboardExport.save(.text("x"), in: directory, name: "file",
                                                          format: .custom, customExtension: ext))
        }
        let link = directory.appendingPathComponent("link.txt")
        let missing = directory.appendingPathComponent("missing")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: missing)
        XCTAssertThrowsError(try ClipboardExport.save(.text("x"), in: directory, name: "link", format: .txt))
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["link.txt"])
    }

    func testJSONAndTabularText() throws {
        let invalid = ClipboardContent.text("{broken}")
        XCTAssertThrowsError(try ClipboardExport.save(invalid, in: directory, name: "a", format: .json))
        let json = try ClipboardExport.save(.text("{\"a\":[true, false]}"), in: directory, name: "a", format: .json)
        let formatted = try Data(contentsOf: json)
        XCTAssertTrue(formatted.contains(10))
        XCTAssertEqual(try JSONSerialization.jsonObject(with: formatted) as? [String: [Bool]], ["a": [true, false]])
        let text = "名称\t价格\t备注\r\nA,B\t10\t1\"\nC\t\t"
        let csv = try ClipboardExport.encode(.text(text), format: .csv)
        XCTAssertEqual(String(decoding: csv, as: UTF8.self),
                       "\"名称\",\"价格\",\"备注\"\r\n\"A,B\",\"10\",\"1\"\"\"\r\n\"C\",\"\",\"\"")
        XCTAssertEqual(try ClipboardExport.encode(.text("a,b\n"), format: .csv), Data("a,b\n".utf8))
    }

    func testWeblocOnlyAcceptsWebURLs() throws {
        let value = "https://example.org/path?a=1&b=2"
        let data = try ClipboardExport.encode(.text(value + "\n"), format: .webloc)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        XCTAssertEqual(plist as? [String: String], ["URL": value])
        for invalid in ["file:///tmp/sample", "javascript:alert(1)", "https://", "https://a\nhttps://b",
                        "https://test@example.org", "plain text"] {
            XCTAssertFalse(ClipboardExport.formats(for: .text(invalid)).contains(.webloc))
            XCTAssertThrowsError(try ClipboardExport.encode(.text(invalid), format: .webloc))
        }
    }

    func testConvertPNGAndJPEGWithOriginalResolution() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 16, height: 9, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let png = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let original = ClipboardContent.image(data: png as Data, type: UTType.png.identifier, width: 16, height: 9)
        XCTAssertEqual(try ClipboardExport.encode(original, format: .png), png as Data)
        let jpeg = try ClipboardExport.save(original, in: directory, name: "photo", format: .jpg)
        let converted = ClipboardContent.image(data: try Data(contentsOf: jpeg), type: UTType.jpeg.identifier,
                                               width: 16, height: 9)
        let back = try ClipboardExport.save(converted, in: directory, name: "photo", format: .png)
        for (url, type) in [(jpeg, UTType.jpeg), (back, UTType.png)] {
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetType(source) as String?, type.identifier)
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(image.width, 16)
            XCTAssertEqual(image.height, 9)
            if type == .jpeg {
                context.draw(image, in: CGRect(x: 0, y: 0, width: 16, height: 9))
                let pixel = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
                XCTAssertTrue((0..<4).allSatisfy { pixel[$0] > 250 }, "JPEG must flatten transparent pixels onto white")
            }
        }
        let webp = try ClipboardExport.save(original, in: directory, name: "photo", format: .webp)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(webp as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.webP.identifier)
        let bytes = try Data(contentsOf: webp)
        if let estimate = ClipboardExport.estimatedWebPBytes(for: original) {
            XCTAssertEqual(bytes.count, estimate)
        }
        let existing = ClipboardContent.image(data: bytes, type: UTType.webP.identifier, width: 16, height: 9)
        XCTAssertEqual(try ClipboardExport.encode(existing, format: .webp), bytes)
    }

    func testWebPFallbackDecodesOpaqueAndTransparentPixels() throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        let format = try XCTUnwrap(vImage_CGImageFormat(
            bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: space, bitmapInfo: info
        ))
        for (width, height, alpha) in [(1, 1, false), (257, 3, true), (16_383, 1, false), (16_384, 1, true)] {
            var rgba = [UInt8]()
            for i in 0..<(width * height) {
                let value = UInt8(truncatingIfNeeded: i)
                rgba.append(contentsOf: [value, ~value, value ^ 0x5A, alpha ? value : 255])
            }
            let provider = try XCTUnwrap(CGDataProvider(data: Data(rgba) as CFData))
            let input = try XCTUnwrap(CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: space, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent
            ))
            if width > 16_383 {
                XCTAssertThrowsError(try ClipboardExportWebP.encode(input)) { error in
                    XCTAssertEqual(error as? ClipboardExportError, .webPDimensions)
                }
                continue
            }
            let data = try ClipboardExportWebP.encode(input)
            XCTAssertEqual(data[24] & 0x10, alpha ? 0x10 : 0)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil), "width \(width)")
            XCTAssertEqual(decoded.width, width)
            XCTAssertEqual(decoded.height, height)
            let output = try vImage_Buffer(cgImage: decoded, format: format)
            defer { output.free() }
            for y in 0..<height {
                let start = y * width * 4
                let row = Data(bytes: output.data.advanced(by: y * output.rowBytes), count: width * 4)
                XCTAssertEqual(row, Data(rgba[start..<(start + width * 4)]))
            }
        }
    }
}
