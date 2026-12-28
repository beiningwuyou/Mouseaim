import XCTest
@testable import MacMouseCore

final class TextCaptureGeometryTests: XCTestCase {
    private let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let secondary = CGRect(x: -1280, y: -200, width: 1280, height: 800)

    func testPlaceResultOnMajorityDisplay() {
        let displays = [display, secondary]
        XCTAssertEqual(TextCaptureGeometry.preferredDisplay(
            for: CGRect(x: -360, y: 150, width: 400, height: 120), displays: displays), 1)
        XCTAssertEqual(TextCaptureGeometry.preferredDisplay(
            for: CGRect(x: -4, y: 150, width: 400, height: 120), displays: displays), 0)
        XCTAssertNil(TextCaptureGeometry.preferredDisplay(
            for: CGRect(x: -100, y: 800, width: 40, height: 40), displays: displays))
        XCTAssertNil(TextCaptureGeometry.preferredDisplay(for: .zero, displays: displays))
    }

    func testImageIsClippedToWindowWithoutWideningFractionalBounds() {
        let image = CGRect(x: -1322, y: -90.3, width: 172.4, height: 130)
        XCTAssertEqual(TextCaptureGeometry.imageRegion(image, at: CGPoint(x: -1210, y: 10), window: secondary),
                       CGRect(x: -1280, y: -90, width: 130, height: 129))
    }

    func testOnlyImageAtOriginalPressCanBeUsed() {
        let image = CGRect(x: 200, y: 300, width: 100, height: 40)
        XCTAssertNil(TextCaptureGeometry.imageRegion(image, at: CGPoint(x: 240, y: 365), window: display))
        XCTAssertNil(TextCaptureGeometry.imageRegion(image, at: CGPoint(x: 240, y: 320), window: secondary))
        XCTAssertNil(TextCaptureGeometry.imageRegion(.infinite, at: .zero, window: display))
        XCTAssertNil(TextCaptureGeometry.imageRegion(CGRect(x: 0, y: 0, width: 1, height: 20),
                                                     at: .zero, window: display))
    }
}
