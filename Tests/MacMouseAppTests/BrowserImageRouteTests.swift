import Foundation
import XCTest
@testable import MacMouseApp

final class BrowserImageRouteTests: XCTestCase {
    private let feed = URL(string: "https://www.pinterest.com/")!
    private let asset = URL(string: "https://i.pinimg.com/736x/aa/bb/cc/flower.jpg")!
    private let article = URL(string: "https://example.org/article")!
    private let photo = URL(string: "https://example.org/photos/peach.png")!

    func testPinDetailTakesPriorityEvenWithoutAnImageNode() {
        for host in ["pinterest.com", "www.pinterest.com", "fr.pinterest.com"] {
            let page = URL(string: "https://\(host)/search/pins/?q=garden")!
            let card = URL(string: "https://\(host)/pin/490827634859926584/?source=feed#details")!
            let detail = URL(string: "https://\(host)/pin/490827634859926584/")!
            let links = WebImageLinks(image: asset, link: card, document: page)
            XCTAssertEqual(BrowserImageRoute.decide(links, hasImage: true), .open(detail))
            let overlay = WebImageLinks(link: card, document: page, overlaid: true)
            XCTAssertEqual(BrowserImageRoute.decide(overlay, hasImage: false), .open(detail))
        }
    }

    func testCurrentPinOrMissingLinkUsesImageInsteadOfReopeningThePage() {
        let page = URL(string: "https://www.pinterest.com/pin/123456789/")!
        let same = URL(string: "https://www.pinterest.com/pin/123456789/?source=search#preview")!
        let links = WebImageLinks(image: asset, link: same, document: page)
        let original = URL(string: "https://i.pinimg.com/originals/aa/bb/cc/flower.jpg")!
        XCTAssertEqual(BrowserImageRoute.decide(links, hasImage: true), .preferOriginal(original, fallback: asset))
        XCTAssertEqual(BrowserImageRoute.decide(.init(image: asset, document: feed), hasImage: true), .open(asset))
        XCTAssertEqual(BrowserImageRoute.decide(.init(link: page, document: page), hasImage: true), .unavailable)
        XCTAssertEqual(BrowserImageRoute.decide(.init(document: feed), hasImage: false), .unavailable)
    }

    func testPinLinkMustBeAnActualNumericPinOnPinterest() {
        for candidate in [
            "https://www.pinterest.com/pin/123abc/",
            "https://www.pinterest.com/pin/123/edit/",
            "https://www.pinterest.com/pin/",
            "https://www.pinterest.com/ideas/123/",
            "https://pinterest.com.example.org/pin/123/",
            "https://fakepinterest.com/pin/123/",
            "https://guest:demo@www.pinterest.com/pin/123/"
        ] {
            let links = WebImageLinks(link: URL(string: candidate)!, document: feed)
            XCTAssertEqual(BrowserImageRoute.decide(links, hasImage: true), .unavailable, candidate)
        }
        let fake = URL(string: "https://pinterest.com.example.org/")!
        let card = URL(string: "https://pinterest.com.example.org/pin/123/")!
        let links = WebImageLinks(link: card, document: fake)
        XCTAssertEqual(BrowserImageRoute.decide(links, hasImage: true, captureFailed: true), .unavailable)
    }

    func testRegularImageCapturesUnlessCoveredOrCaptureFailed() {
        var links = WebImageLinks(image: photo, link: URL(string: "https://example.org/shop"), document: article)
        XCTAssertEqual(BrowserImageRoute.decide(links, hasImage: true), .capture)
        XCTAssertEqual(BrowserImageRoute.decide(links, hasImage: true, captureFailed: true), .open(photo))
        links.overlaid = true
        XCTAssertEqual(BrowserImageRoute.decide(links, hasImage: true), .open(photo))
    }

    func testOrdinaryAnchorDoesNotBecomeAnImageDestination() {
        let links = WebImageLinks(link: URL(string: "https://example.org/products/123"), document: article)
        for hasImage in [true, false] {
            XCTAssertEqual(BrowserImageRoute.decide(links, hasImage: hasImage), .capture)
            XCTAssertEqual(BrowserImageRoute.decide(links, hasImage: hasImage, captureFailed: true), .unavailable)
        }
    }

    func testUnsafeAndSelfReferencingSourcesAreNeverOpened() {
        for candidate in [
            "file:///tmp/photo.jpg", "data:image/png;base64,AA==", "javascript:void(0)",
            "https://guest:demo@example.org/photo.jpg", photo.absoluteString
        ] {
            let links = WebImageLinks(image: URL(string: candidate)!, document: photo)
            XCTAssertEqual(BrowserImageRoute.decide(links, hasImage: true, captureFailed: true), .unavailable, candidate)
        }
    }

    @MainActor
    func testOpeningPinDoesNotCaptureOrAddAnAttachment() async throws {
        let pin = URL(string: "https://www.pinterest.com/pin/123456/")!
        let hit = TranslationTarget.webSurface(.init(viewport: CGRect(x: 0, y: 0, width: 800, height: 600),
            hit: nil, links: .init(link: pin, document: feed)))
        var opened: [URL] = []
        let result = try await BrowserBasketSelection.process(resolve: { hit },
            capture: { _ in XCTFail("A pin card must never be captured"); return Data() },
            open: { opened.append($0) })
        guard case .opened = result else { return XCTFail("Unexpected basket attachment") }
        XCTAssertEqual(opened, [pin])
    }

    @MainActor
    func testCaptureAndFallbackAreExclusiveAndRecheckTheOriginalPage() async throws {
        let area = CGRect(x: 20, y: 30, width: 120, height: 180)
        let original = TranslationTarget.webImage(area, .init(image: photo, document: article))
        let replacement = TranslationTarget.webImage(area, .init(image: asset, document: article))
        for failed in [true, false] {
            for changed in [true, false] {
                var attempts = 0
                var captured = 0
                var opened: [URL] = []
                do {
                    let result = try await BrowserBasketSelection.process(resolve: {
                        attempts += 1
                        return attempts == 2 && changed ? replacement : original
                    }, capture: { _ in
                        captured += 1
                        if failed { throw BrowserBasketSelection.Failure.permission }
                        return Data([1, 2, 3])
                    }, open: { opened.append($0) })
                    XCTAssertFalse(changed)
                    switch result {
                    case .opened: XCTAssertTrue(failed)
                    case .collected(.image(let data)):
                        XCTAssertFalse(failed)
                        XCTAssertEqual(data, Data([1, 2, 3]))
                    default: XCTFail("Unexpected content")
                    }
                } catch BrowserBasketSelection.Failure.changed {
                    XCTAssertTrue(changed)
                }
                XCTAssertEqual(captured, 1)
                XCTAssertEqual(attempts, 2)
                XCTAssertEqual(opened, failed && !changed ? [photo] : [])
            }
        }
    }

    @MainActor
    func testSelectionAndProtectedFieldsNeverNavigate() async throws {
        for hit in [TranslationTarget.protected, .text("原文")] {
            do {
                let result = try await BrowserBasketSelection.process(resolve: { hit },
                    capture: { _ in XCTFail("Unexpected capture"); return Data() },
                    open: { _ in XCTFail("Unexpected page open") })
                guard case .collected(.text("原文")) = result else { return XCTFail("Missing text") }
                XCTAssertEqual(hit, .text("原文"))
            } catch BrowserBasketSelection.Failure.protected {
                XCTAssertEqual(hit, .protected)
            }
        }
    }
}
