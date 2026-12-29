import Foundation
import XCTest
@testable import MacMouseApp

final class OriginalImageProbeTests: XCTestCase {
    private let url = URL(string: "https://i.pinimg.com/originals/aa/bb/cc/photo.jpg")!

    func testRequestDoesNotIncludeUserContext() {
        let request = OriginalImageProbe.request(for: url)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=0-31")
        XCTAssertFalse(request.httpShouldHandleCookies)
        for key in ["Authorization", "Cookie", "Referer"] {
            XCTAssertNil(request.value(forHTTPHeaderField: key))
        }
        XCTAssertLessThanOrEqual(request.timeoutInterval, 2.5)
    }

    func testHTTPResponseMustBeForThatImageAndStartAtByteZero() {
        func accepts(_ status: Int, type: String = "image/jpeg", range: String? = nil,
                     disposition: String? = nil, destination: URL? = nil) -> Bool {
            var fields = ["Content-Type": type]
            fields["Content-Range"] = range
            fields["Content-Disposition"] = disposition
            let response = HTTPURLResponse(url: destination ?? url, statusCode: status,
                                           httpVersion: nil, headerFields: fields)!
            return OriginalImageProbe.accepts(response, for: url)
        }
        XCTAssertTrue(accepts(200))
        XCTAssertTrue(accepts(206, range: "bytes 0-31/32870"))
        XCTAssertFalse(accepts(206, range: "bytes 1-32/32870"))
        XCTAssertFalse(accepts(200, type: "text/html"))
        XCTAssertFalse(accepts(200, disposition: "attachment; filename=large.jpg"))
        XCTAssertFalse(accepts(200, destination: URL(string: "https://example.com/photo.jpg")))
        for status in [204, 301, 302, 304, 401, 403, 404, 416, 429, 500] {
            XCTAssertFalse(accepts(status))
        }
    }

    func testRejectsErrorAndLoginPagesEvenIfMislabeled() {
        let padding = [UInt8](repeating: 0, count: 20)
        XCTAssertTrue(OriginalImageProbe.isImage([255,216,255,224] + padding))
        XCTAssertTrue(OriginalImageProbe.isImage([137,80,78,71,13,10,26,10] + padding))
        XCTAssertTrue(OriginalImageProbe.isImage(Array("RIFF1234WEBP".utf8)))
        XCTAssertTrue(OriginalImageProbe.isImage(Array("0000ftypavif".utf8)))
        XCTAssertFalse(OriginalImageProbe.isImage(Array("<html>please sign in".utf8)))
        XCTAssertFalse(OriginalImageProbe.isImage(Array("RIFF1234WAVE".utf8)))
        XCTAssertFalse(OriginalImageProbe.isImage([255,216,255]))
    }
}
