import Foundation
import XCTest
@testable import MacMouseApp

final class OriginalImageURLTests: XCTestCase {
    private func assertVariant(_ source: String, _ expected: String, line: UInt = #line) throws {
        let sized = try XCTUnwrap(URL(string: source), line: line)
        let original = try XCTUnwrap(OriginalImageURL.candidate(for: sized), line: line)
        XCTAssertEqual(original.absoluteString, expected, line: line)
        XCTAssertTrue(OriginalImageURL.isKnownImage(sized), line: line)
        XCTAssertTrue(OriginalImageURL.isKnownImage(original), line: line)
        XCTAssertNil(OriginalImageURL.candidate(for: original), line: line)
    }

    func testPinterestChangesOnlySizeDirectory() throws {
        for size in ["236x", "474x", "564x", "736x", "1200x"] {
            let key = "aa/bb/cc/aabbcc0123456789aabbcc0123456789.jpg"
            try assertVariant("https://i.pinimg.com/\(size)/\(key)", "https://i.pinimg.com/originals/\(key)")
        }
        try assertVariant("https://I.PINIMG.COM:443/736x/ab/cd/ef/photo.png#preview",
                          "https://i.pinimg.com/originals/ab/cd/ef/photo.png")
    }

    func testGalleryVariantsDropProcessingParameters() throws {
        let photo = "https://images.unsplash.com/photo-1234567890123-abcd12345678"
        try assertVariant(photo + "?ixid=aBcDE%3D%3D&ixlib=rb-4.1.0&auto=format&fit=crop&w=780&q=80", photo)
        XCTAssertTrue(OriginalImageURL.isKnownImage(URL(string: photo + "?ixlib=rb-4.1.0")!))
        XCTAssertNil(OriginalImageURL.candidate(for: URL(string: photo + "?ixlib=rb-4.1.0")!))
        let pexels = "https://images.pexels.com/photos/123456/pexels-photo-123456.jpeg"
        try assertVariant(pexels + "?auto=compress&cs=tinysrgb&w=900&h=610&dpr=2", pexels)
        let shot = "https://cdn.dribbble.com/userupload/12345/file/original-abcd1234.png"
        try assertVariant(shot + "?resize=752x&vertical=center", shot)
        try assertVariant("https://mir-s3-cdn-cf.behance.net/project_modules/max_1200/a12d456.abc123.jpg",
                          "https://mir-s3-cdn-cf.behance.net/project_modules/source/a12d456.abc123.jpg")
    }

    func testProductVariantsPreserveIdentity() throws {
        try assertVariant("https://m.media-amazon.com/images/I/81ab+CdEL._AC_SL1500_.jpg",
                          "https://m.media-amazon.com/images/I/81ab+CdEL.jpg")
        try assertVariant("https://img.alicdn.com/bao/uploaded/i4/1234/O1CNABC_!!1234.jpg_400x400q90.jpg_.webp",
                          "https://img.alicdn.com/bao/uploaded/i4/1234/O1CNABC_!!1234.jpg")
        try assertVariant("https://img12.360buyimg.com/n1/s450x450_jfs/t1/123/45/image.jpg.avif",
                          "https://img12.360buyimg.com/n0/jfs/t1/123/45/image.jpg")
        try assertVariant("https://i.etsystatic.com/1234/r/il/a1b2c3/5678/il_794xN.5678_abcd.jpg",
                          "https://i.etsystatic.com/1234/r/il/a1b2c3/5678/il_fullxfull.5678_abcd.jpg")
    }

    func testRejectsAmbiguousImagesAndUnknownQueryParameters() throws {
        let path = "/736x/a1/b2/c3/photo.jpg"
        let image = "https://i.pinimg.com" + path
        let photo = "https://images.unsplash.com/photo-1234567890123-abcd12345678?w=800"
        for raw in [
            "http://i.pinimg.com" + path, "https://i.pinimg.com.evil.org" + path,
            "https://user@i.pinimg.com" + path, "https://i.pinimg.com:8443" + path,
            "https://i.pinimg.com/736x/aa/%2e%2e/cc/photo.jpg",
            "https://i.pinimg.com/736x/aa/bb/cc/ab%2Fcd.jpg",
            "https://i.pinimg.com/736x/aa/bb/cc/photo.svg",
            "https://i.pinimg.com/other/736x/aa/bb/cc/photo.jpg",
            image + "?token=test", photo + "&s=example", photo + "&redirect=https://example.org",
            photo + "&w=4%26token%3Dtest", "https://images.unsplash.com/login?w=640",
            "https://img12.360buyimg.com.evil.org/n1/jfs/t1/10/item.jpg",
            "https://m.media-amazon.com/images/other/item._AC_.jpg"
        ] {
            let input = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(OriginalImageURL.isKnownImage(input), raw)
            XCTAssertNil(OriginalImageURL.candidate(for: input), raw)
        }
    }
}
