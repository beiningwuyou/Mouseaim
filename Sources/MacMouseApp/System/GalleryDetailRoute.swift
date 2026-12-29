import Foundation

/// Only follow a card within the same known gallery or marketplace. Match
/// by item ID so tracking parameters, localized titles and aliases cannot
/// cause a second double-click to reopen the current item.
enum GalleryDetailRoute {
    static func supports(_ document: URL?) -> Bool { Page(document) != nil }

    static func isDetail(_ document: URL?) -> Bool { Page(document)?.item != nil }

    static func detail(_ link: URL?, from document: URL?) -> URL? {
        guard let page = Page(document), let card = Page(link), page.site == card.site,
              let target = card.item, target.id != page.item?.id else { return nil }
        return target.url
    }

    private struct Page {
        let site: String
        let components: URLComponents

        init?(_ url: URL?) {
            guard let url, url.absoluteString.utf8.count <= 8192,
                  let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
                  parts.port == nil || parts.port == 443, let host = parts.percentEncodedHost?.lowercased()
            else { return nil }
            switch host {
            case "jd.com", "www.jd.com", "search.jd.com", "list.jd.com", "item.jd.com":
                site = "jd.com"
            case "taobao.com", "www.taobao.com", "s.taobao.com", "item.taobao.com":
                site = "taobao.com"
            case "tmall.com", "www.tmall.com", "list.tmall.com", "detail.tmall.com":
                site = "tmall.com"
            default:
                site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                guard ["unsplash.com", "pexels.com", "pixabay.com", "behance.net", "dribbble.com",
                       "huaban.com", "etsy.com", "amazon.com", "amazon.co.uk", "amazon.co.jp",
                       "amazon.ca", "amazon.de", "amazon.fr", "amazon.it", "amazon.es",
                       "amazon.in", "amazon.com.au"].contains(site) else { return nil }
            }
            components = parts
        }

        var item: (id: String, url: URL)? {
            let path = components.path
            guard path.utf8.count <= 1024,
                  !components.percentEncodedPath.lowercased().contains("%2f") else { return nil }
            var target = components
            target.query = nil
            target.fragment = nil
            let id: String
            switch site {
            case "unsplash.com":
                guard let match = path.wholeMatch(of: #//photos/(?:[\p{L}\p{M}\p{N}_-]+-)?([A-Za-z0-9_-]{11})/?/#)
                else { return nil }
                id = String(match.1)
            case "pexels.com", "pixabay.com":
                guard let match = path.wholeMatch(of: #//(?:[a-z]{2}(?:-[a-z]{2})?/)?(photo|photos|illustrations|vectors)/(?:[\p{L}\p{M}\p{N}_-]+-)?([1-9][0-9]{0,19})/?/#),
                      (match.1 == "photo") == (site == "pexels.com") else { return nil }
                id = String(match.2)
            case "behance.net":
                guard let match = path.wholeMatch(of: #//gallery/([1-9][0-9]{0,19})(?:/[\p{L}\p{M}\p{N}_-]+)?/?/#)
                else { return nil }
                id = String(match.1)
                target.path = "/gallery/\(id)"
            case "dribbble.com":
                guard let match = path.wholeMatch(of: #//shots/([1-9][0-9]{0,19})(?:-[\p{L}\p{M}\p{N}_-]+)?/?/#)
                else { return nil }
                id = String(match.1)
            case "huaban.com":
                guard let match = path.wholeMatch(of: #//pins/([1-9][0-9]{0,19})/?/#) else { return nil }
                id = String(match.1)
            case "etsy.com":
                guard let match = path.wholeMatch(of: #//(?:[a-z]{2}/)?listing/([1-9][0-9]{0,19})(?:/[\p{L}\p{M}\p{N}_-]+)?/?/#)
                else { return nil }
                id = String(match.1)
                target.path = "/listing/\(id)"
            case "jd.com":
                guard components.host?.lowercased() == "item.jd.com",
                      let match = path.wholeMatch(of: #//([1-9][0-9]{0,19})\.html/#) else { return nil }
                id = String(match.1)
            case "taobao.com", "tmall.com":
                let host = site == "taobao.com" ? "item.taobao.com" : "detail.tmall.com"
                guard components.host?.lowercased() == host, path == "/item.htm",
                      let ids = components.queryItems?.filter({ $0.name == "id" }), ids.count == 1,
                      let value = ids[0].value, value.wholeMatch(of: /[1-9][0-9]{0,19}/) != nil else { return nil }
                id = value
                target.queryItems = [URLQueryItem(name: "id", value: id)]
            default:
                guard site.hasPrefix("amazon."),
                      let match = path.wholeMatch(of: #//(?:(?:[\p{L}\p{M}\p{N}_-]+/)?dp|gp/product)/([A-Z0-9]{10})(?:/ref=[a-zA-Z0-9_-]+)?/?/#)
                else { return nil }
                id = String(match.1)
                target.path = "/dp/\(id)"
            }
            return target.url.map { (id, $0) }
        }
    }
}
