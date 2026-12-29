import Foundation
import XCTest
@testable import MacMouseApp

@MainActor
final class BrowserOriginalTests: XCTestCase {
    private let document = URL(string: "https://www.pinterest.com/pin/12345/")!
    private let current = URL(string: "https://i.pinimg.com/736x/ab/cd/ef/abcdef.jpg")!
    private let original = URL(string: "https://i.pinimg.com/originals/ab/cd/ef/abcdef.jpg")!
    private let rect = CGRect(x: 10, y: 40, width: 428, height: 642)
    private var target: TranslationTarget { .webImage(rect, .init(image: current, document: document)) }

    func testSingleBrowserDestinationForBothProbeResults() async throws {
        for available in [true, false] {
            let hit = target
            var probes: [URL] = []
            var opened: [URL] = []
            let result = try await BrowserBasketSelection.process(resolve: { hit },
                capture: { _ in XCTFail("Unexpected screenshot"); return Data() },
                verifyOriginal: { probes.append($0); return available }, open: { opened.append($0) })
            guard case .opened(let kind) = result else { return XCTFail("No attachment expected") }
            XCTAssertEqual(kind, available ? .original : .fallback)
            XCTAssertEqual(probes, [original])
            XCTAssertEqual(opened, [available ? original : current])
        }
    }

    func testReverseCourseOnlyAfterExplicitLaunchFailure() async throws {
        let hit = target
        var opened: [URL] = []
        let result = try await BrowserBasketSelection.process(resolve: { hit },
            capture: { _ in XCTFail(); return Data() }, verifyOriginal: { _ in true }, open: { url in
                opened.append(url)
                if opened.count == 1 { throw BrowserBasketSelection.Failure.open }
            })
        guard case .opened(.fallback) = result else { return XCTFail("Expected current image") }
        XCTAssertEqual(opened, [original, current])
    }

    func testChangedItemDuringProbeCancelsEitherNavigation() async throws {
        for available in [true, false] {
            let hit = target
            var checking = false
            let different = TranslationTarget.webImage(rect, .init(image: original, document: document))
            do {
                _ = try await BrowserBasketSelection.process(resolve: { checking ? different : hit },
                    capture: { _ in XCTFail(); return Data() }, verifyOriginal: { _ in
                        checking = true
                        return available
                    }, open: { _ in XCTFail("Opened an unrelated image") })
                XCTFail("Expected a stale target")
            } catch BrowserBasketSelection.Failure.changed {}
        }
    }

    func testCancellationDuringProbeDoesNotLaunchFallback() async throws {
        let hit = target
        let task = Task { @MainActor in
            try await BrowserBasketSelection.process(resolve: { hit },
                capture: { _ in XCTFail(); return Data() }, verifyOriginal: { _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return false
                }, open: { _ in XCTFail("No tab should be opened") })
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testNeitherCardsNorAlreadyOriginalImagesAreProbed() async throws {
        let card = URL(string: "https://www.pinterest.com/pin/54321/")!
        let signed = URL(string: current.absoluteString + "?token=example")!
        for (image, link, expected) in [(current, card, card), (original, document, original), (signed, document, signed)] {
            let hit = TranslationTarget.webImage(rect, .init(image: image, link: link, document: document))
            var opened: [URL] = []
            let outcome = try await BrowserBasketSelection.process(resolve: { hit },
                capture: { _ in XCTFail(); return Data() }, verifyOriginal: { _ in XCTFail(); return false },
                open: { opened.append($0) })
            guard case .opened(.page) = outcome else { return XCTFail() }
            XCTAssertEqual(opened, [expected])
        }
    }

    func testOtherSitesResolveCardBeforeImageAndIgnoreExternalShopLinks() async throws {
        for (feed, detail, sized, full) in [
            ("www.amazon.com/s?k=lamp", "www.amazon.com/dp/B0ADC2H3V4",
             "m.media-amazon.com/images/I/81Abc._AC_SL750_.jpg", "m.media-amazon.com/images/I/81Abc.jpg"),
            ("unsplash.com/", "unsplash.com/photos/3PmwYw2uErY",
             "images.unsplash.com/photo-1234567890123-abcdef123456?w=600", "images.unsplash.com/photo-1234567890123-abcdef123456"),
            ("www.pexels.com/", "www.pexels.com/photo/house-in-fog-111231/",
             "images.pexels.com/photos/111231/pexels-photo-111231.jpeg?w=700", "images.pexels.com/photos/111231/pexels-photo-111231.jpeg"),
            ("huaban.com/", "huaban.com/pins/123456789",
             "gd-hbimg.huaban.com/abcdef0123456789abcdef0123456789abcdef01-56789_fw658webp",
             "gd-hbimg.huaban.com/abcdef0123456789abcdef0123456789abcdef01-56789")
        ] {
            let page = URL(string: "https://" + detail)!
            let image = URL(string: "https://" + sized)!
            let big = URL(string: "https://" + full)!
            let card = WebImageLinks(image: image, link: page, document: URL(string: "https://" + feed))
            XCTAssertEqual(BrowserImageRoute.decide(card, hasImage: true), .open(page))
            XCTAssertEqual(BrowserImageRoute.decide(card, hasImage: false), .open(page))
            let links = WebImageLinks(image: image, link: URL(string: "https://example.org/save"), document: page)
            XCTAssertEqual(BrowserImageRoute.decide(links, hasImage: true), .preferOriginal(big, fallback: image))
            let article = WebImageLinks(image: image, link: page, document: URL(string: "https://example.org/read"))
            XCTAssertEqual(BrowserImageRoute.decide(article, hasImage: true), .capture)
        }
    }

    func testKeepOpaqueQueryForTheBrowserOnly() async {
        let image = URL(string: "https://images.unsplash.com/photo-1234567890123-abcdef123456?w=600&s=example")!
        let links = WebImageLinks(image: image, document: URL(string: "https://unsplash.com/photos/3PmwYw2uErY"))
        XCTAssertEqual(BrowserImageRoute.decide(links, hasImage: true), .open(image))
    }
}
