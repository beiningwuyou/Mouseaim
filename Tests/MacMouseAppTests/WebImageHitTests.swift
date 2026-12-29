import AppKit
import XCTest
@testable import MacMouseApp

final class WebImageHitTests: XCTestCase {
    private let viewport = CGRect(x: -1000, y: 90, width: 950, height: 780)
    private let point = CGPoint(x: -640, y: 146)

    func testOverlayFindsSiblingImageAndRespectsScrollClip() {
        let thumb = CGRect(x: -670, y: 40, width: 166, height: 180)
        let scroll = CGRect(x: -840, y: 110, width: 385, height: 420)
        let other = CGRect(x: -480, y: 95, width: 150, height: 130)
        // A browser overlay button and a link live under the same card.
        let nodes: [Int: WebImageHitTest.Node] = [
            1: .init(role: kAXImageRole, frame: other, protected: false),
            2: .init(role: "AXLink", frame: thumb, protected: false),
            3: .init(role: kAXScrollAreaRole, frame: scroll, protected: false),
            4: .init(role: kAXImageRole, frame: thumb, protected: false)
        ]
        let edges = [0: [1, 2], 2: [3], 3: [4]]
        var called = false
        XCTAssertEqual(WebImageHitTest.search(at: point, roots: [5, 0], viewport: viewport, equal: ==,
            children: { edges[$0] ?? [] }, describe: { nodes[$0]! },
            onImage: { image, parent, link, behindHit in
                called = true
                XCTAssertEqual(image, 4)
                XCTAssertEqual(parent, 3)
                XCTAssertEqual(link, 2)
                XCTAssertTrue(behindHit)
            }), .image(thumb.intersection(scroll)))
        XCTAssertTrue(called)
    }

    func testNormalLinkedImageHasNoOverlayAndUnrelatedLinksAreIgnored() {
        let area = CGRect(x: -710, y: 115, width: 120, height: 170)
        let nodes: [Int: WebImageHitTest.Node] = [
            1: .init(role: "AXLink", frame: area.offsetBy(dx: -200, dy: 0), protected: false),
            2: .init(role: "AXLink", frame: area, protected: false),
            3: .init(role: kAXImageRole, frame: area, protected: false)
        ]
        let edges = [0: [1, 2], 2: [3]]
        let result = WebImageHitTest.search(at: point, roots: [0], viewport: viewport, equal: ==,
            children: { edges[$0] ?? [] }, describe: { nodes[$0]! },
            onImage: { image, _, link, behindHit in
                XCTAssertEqual(image, 3)
                XCTAssertEqual(link, 2)
                XCTAssertFalse(behindHit)
            })
        XCTAssertEqual(result, .image(area))
    }

    func testSiblingLinkMustBeUniqueAndMatchVisibleCard() {
        let area = CGRect(x: -710, y: 115, width: 120, height: 170)
        let nodes: [WebImageHitTest.Node] = [
            .init(role: kAXImageRole, frame: area, protected: false),
            .init(role: kAXButtonRole, frame: area, protected: false),
            .init(role: "AXLink", frame: area.offsetBy(dx: 120, dy: 0), protected: false),
            .init(role: "AXLink", frame: viewport, protected: false),
            .init(role: "AXLink", frame: CGRect(x: -660, y: 120, width: 40, height: 32), protected: false),
            .init(role: "AXLink", frame: area, protected: false),
            .init(role: "AXLink", frame: area, protected: false),
            .init(role: "AXLink", frame: area, protected: true)
        ]
        func candidate(_ indices: [Int]) -> Int? {
            WebImageHitTest.siblingLink(in: 0, at: point, image: area, viewport: viewport,
                                        children: { _ in indices }, describe: { nodes[$0] })
        }
        XCTAssertNil(candidate([0, 1, 2, 3, 4]))
        XCTAssertEqual(candidate([0, 1, 2, 3, 4, 5]), 5)
        XCTAssertNil(candidate([0, 5, 6]))
        XCTAssertNil(candidate([7]))
        XCTAssertNil(candidate(Array(repeating: 0, count: 12) + [5]))
    }

    func testImageLessTileRequiresOneMatchingLinkOutsideControls() {
        let tile = CGRect(x: -710, y: 115, width: 120, height: 170)
        let nodes: [Int: WebImageHitTest.Node] = [
            1: .init(role: kAXGroupRole, frame: tile, protected: false),
            2: .init(role: "AXLink", frame: tile, protected: false),
            3: .init(role: "AXLink", frame: tile, protected: false),
            4: .init(role: "AXLink", frame: tile.offsetBy(dx: 130, dy: 0), protected: false),
            5: .init(role: "AXLink", frame: tile.insetBy(dx: -110, dy: -20), protected: false),
            6: .init(role: kAXScrollAreaRole, frame: tile, protected: false),
            7: .init(role: kAXButtonRole, frame: tile, protected: false)
        ]
        func candidate(_ edges: [Int: [Int]], hit: CGRect?) -> Int? {
            var link: Int?
            let result = WebImageHitTest.search(at: point, roots: [0], viewport: viewport, equal: ==,
                children: { edges[$0] ?? [] }, describe: { nodes[$0]! }, matchingHit: hit,
                onSurfaceLink: { link = $0 })
            XCTAssertEqual(result, .missing)
            return link
        }
        XCTAssertEqual(candidate([0: [1, 4], 1: [2]], hit: tile), 2)
        XCTAssertNil(candidate([0: [1], 1: [2, 3]], hit: tile))
        XCTAssertNil(candidate([0: [6], 6: [5]], hit: tile))
        XCTAssertNil(candidate([0: [7], 7: [2]], hit: tile))
        XCTAssertNil(candidate([0: [2]], hit: nil))
        XCTAssertNil(candidate([0: [2]], hit: viewport))
    }

    func testSurfaceLinkCannotOverrideImageOrProtectedContent() {
        let tile = CGRect(x: -710, y: 115, width: 120, height: 170)
        for blocked in [false, true] {
            let link = WebImageHitTest.Node(role: "AXLink", frame: tile, protected: false)
            let image = WebImageHitTest.Node(role: kAXImageRole, frame: tile, protected: blocked)
            let result = WebImageHitTest.search(at: point, roots: [0], viewport: viewport, equal: ==,
                children: { $0 == 0 ? [1, 2] : [] },
                describe: { $0 == 1 ? link : image },
                matchingHit: tile, onSurfaceLink: { _ in XCTFail("Premature link") })
            XCTAssertEqual(result, blocked ? .protected : .image(tile))
        }
    }

    func testWebSurfaceIdentityIncludesDocumentAndImageLinks() {
        let page = WebPageSurface(viewport: viewport, hit: nil)
        var changed = page
        changed.links.document = URL(string: "https://example.org/page")
        XCTAssertNotEqual(page, changed)
        let withoutImage = changed
        changed.links.image = URL(string: "https://example.org/image.png")
        XCTAssertNotEqual(withoutImage, changed)
        let withoutLink = changed
        changed.links.link = URL(string: "https://example.org/post")
        XCTAssertNotEqual(withoutLink, changed)
    }

    func testSkipsOutsideTargetsAndStopsAtProtectedContent() {
        let thumb = CGRect(x: -710, y: 115, width: 120, height: 170)
        let result = WebImageHitTest.search(at: point, roots: [0], viewport: viewport, equal: ==,
            children: { _ in [1, 2] }, describe: { id in
                XCTAssertEqual(id, 1)
                return .init(role: kAXGroupRole, frame: thumb, protected: true)
            })
        XCTAssertEqual(result, .protected)
        XCTAssertEqual(WebImageHitTest.search(at: .zero, roots: [0], viewport: viewport, equal: ==,
            children: { _ in XCTFail("Outside page"); return [1] },
            describe: { _ in .init(role: kAXImageRole, frame: thumb, protected: false) }), .missing)
    }

    func testWebTraversalHasDepthBudgetAndDoesNotVisitSameNodeTwice() {
        var inspected = Set<Int>()
        let result = WebImageHitTest.search(at: point, roots: [1], viewport: viewport, equal: ==,
            children: { [1, $0, $0+1, $0+1] }, describe: { id in
                XCTAssertTrue(inspected.insert(id).inserted)
                return .init(role: kAXGroupRole, frame: self.viewport, protected: false)
            })
        XCTAssertEqual(result, .missing)
        XCTAssertEqual(inspected, [2, 3, 4, 5, 6])
    }

    func testScreenSampleBoundToOriginalWindowAndDocument() throws {
        let page = WebPageSurface(viewport: viewport, hit: nil)
        let window = CGRect(x: -900, y: 34, width: 648, height: 440)
        let crop = try XCTUnwrap(page.sample(at: point, in: window))
        XCTAssertEqual(crop, viewport.intersection(window))
        XCTAssertNil(page.sample(at: .init(x: -400, y: 67), in: window))
        XCTAssertNil(page.sample(at: .init(x: -911, y: 118), in: window))
        let large = WebPageSurface(viewport: .init(x: 0, y: 0, width: 4000, height: 3900), hit: nil)
        XCTAssertEqual(large.sample(at: .init(x: 1700, y: 2300), in: large.viewport)?.size,
                       CGSize(width: 1280, height: 1280))
    }
}
