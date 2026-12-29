import Foundation
import XCTest
@testable import MacMouseApp

final class GalleryDetailRouteTests: XCTestCase {
    func testCardsKeepOnlyThePublicDetailAddress() {
        let cases = [
            ("unsplash.com", "unsplash.com/photos/sunset-by-a-lake-3PmwYw2uErY", nil),
            ("www.pexels.com", "www.pexels.com/photo/house-in-fog-111231/", nil),
            ("pexels.com", "www.pexels.com/zh-cn/photo/733123/", nil),
            ("pixabay.com", "pixabay.com/photos/sky-and-ocean-39211/", nil),
            ("pixabay.com", "pixabay.com/zh/illustrations/636173/", nil),
            ("behance.net", "www.behance.net/gallery/246810/Nature", "www.behance.net/gallery/246810"),
            ("dribbble.com", "dribbble.com/shots/341952-Design", nil),
            ("huaban.com", "huaban.com/pins/7891234567", nil),
            ("www.etsy.com", "www.etsy.com/uk/listing/1738320/mug", "www.etsy.com/listing/1738320"),
            ("amazon.com", "www.amazon.com/Desk-Lamp/dp/B0ADC2H3V4/ref=abc", "www.amazon.com/dp/B0ADC2H3V4"),
            ("www.amazon.co.jp", "www.amazon.co.jp/gp/product/123456789X", "www.amazon.co.jp/dp/123456789X"),
            ("search.jd.com", "item.jd.com/100011231.html", nil),
            ("s.taobao.com", "item.taobao.com/item.htm?spm=123&id=7493156", "item.taobao.com/item.htm?id=7493156"),
            ("list.tmall.com", "detail.tmall.com/item.htm?id=5838151&skuId=123", "detail.tmall.com/item.htm?id=5838151")
        ]
        for (host, path, clean) in cases {
            let page = URL(string: "https://\(host)/")
            let trailer = path.contains("?") ? "&" : "?"
            let link = URL(string: "https://\(path)\(trailer)ref=card&redirect=https://example.org#extra")
            let expected = URL(string: "https://\(clean ?? path)")!
            XCTAssertTrue(GalleryDetailRoute.supports(page), host)
            XCTAssertFalse(GalleryDetailRoute.isDetail(page), host)
            XCTAssertEqual(GalleryDetailRoute.detail(link, from: page), expected, path)
            XCTAssertTrue(GalleryDetailRoute.isDetail(expected), path)
            XCTAssertNil(GalleryDetailRoute.detail(link, from: expected), path)
        }
    }

    func testAliasesDoNotReopenTheSamePinOrProduct() {
        for (page, link) in [
            ("unsplash.com/photos/4N1A2h8k09w", "unsplash.com/photos/sand-4N1A2h8k09w"),
            ("www.pexels.com/photo/100/", "www.pexels.com/photo/sunrise-100/"),
            ("amazon.com/dp/B0ABCDE123", "www.amazon.com/gp/product/B0ABCDE123"),
            ("www.etsy.com/listing/3210/cup", "etsy.com/listing/3210/cup-fr"),
            ("item.taobao.com/item.htm?id=42", "item.taobao.com/item.htm?skuId=111&id=42")
        ] {
            let current = URL(string: "https://\(page)")
            let candidate = URL(string: "https://\(link)")
            XCTAssertTrue(GalleryDetailRoute.isDetail(current))
            XCTAssertTrue(GalleryDetailRoute.isDetail(candidate))
            XCTAssertNil(GalleryDetailRoute.detail(candidate, from: current))
        }
        let first = URL(string: "https://item.taobao.com/item.htm?id=42")
        let second = URL(string: "https://item.taobao.com/item.htm?id=43")
        XCTAssertEqual(GalleryDetailRoute.detail(second, from: first), second)
    }

    func testRejectsUntrustedOriginsOrCrossSiteCards() {
        let product = URL(string: "https://www.amazon.com/dp/B012345678")
        XCTAssertNil(GalleryDetailRoute.detail(product, from: nil))
        XCTAssertNil(GalleryDetailRoute.detail(nil, from: product))
        for page in [
            "https://example.org", "https://amazon.com.example.org", "https://other.amazon.com",
            "https://notamazon.com", "http://amazon.com", "https://amazon.com:8443",
            "https://name@amazon.com", "https://name:secret@www.amazon.com"
        ] {
            let source = URL(string: page)
            XCTAssertFalse(GalleryDetailRoute.supports(source), page)
            XCTAssertNil(GalleryDetailRoute.detail(product, from: source), page)
            XCTAssertNil(GalleryDetailRoute.detail(URL(string: "\(page)/dp/B012345679"), from: product), page)
        }
        for page in ["https://unsplash.com", "https://www.etsy.com", "https://amazon.co.uk"] {
            XCTAssertNil(GalleryDetailRoute.detail(product, from: URL(string: page)), page)
        }
    }

    func testActionsRedirectsAndMalformedIDsAreNotDetailPages() {
        for path in [
            "unsplash.com/photos/4N1A2h8k09w/download", "unsplash.com/s/photos/red-flowers",
            "www.pexels.com/photo/add-to-collection", "www.pexels.com/photos/123/",
            "pixabay.com/photo/123", "pixabay.com/photos/123/download", "behance.net/gallery/999/a/edit",
            "dribbble.com/shots/1234/like", "huaban.com/pins/999/save", "huaban.com/pins%2F999",
            "www.etsy.com/shop/1234", "www.etsy.com/listing/999/desk/buy",
            "www.amazon.com/dp/B012345678/purchase", "www.amazon.com/sspa/click?url=/dp/B012345678",
            "www.amazon.com/dp/1234", "www.jd.com/123.html", "item.jd.com/123.html/buy",
            "item.taobao.com/item.htm?id=12&id=32", "item.taobao.com/item.htm?id",
            "item.taobao.com/item.htm?id=4%26add", "www.taobao.com/item.htm?id=12345",
            "detail.tmall.com/item.htm?itemId=54321", "detail.tmall.com/item.htm?id=123abc"
        ] {
            let link = URL(string: "https://\(path)")!
            XCTAssertFalse(GalleryDetailRoute.isDetail(link), path)
            XCTAssertNil(GalleryDetailRoute.detail(link, from: URL(string: "https://\(link.host!)/")), path)
        }
    }
}
