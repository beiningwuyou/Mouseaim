import Foundation

/// A card link and the pixels it displays have different destinations.
/// Never use an arbitrary clickable ancestor as a detail page.
enum BrowserImageRoute: Equatable {
    case capture
    case open(URL)
    case preferOriginal(URL, fallback: URL)
    case unavailable

    static func decide(_ links: WebImageLinks, hasImage: Bool, captureFailed: Bool = false) -> Self {
        let page = links.document
        let image = hasImage ? imageURL(links.image, page: page, fromImage: true) : nil
        let pin = pinPage(links.link)
        let onPinterest = pinterestHost(page?.host)
        if onPinterest || (page == nil && pin != nil) {
            if let pin, pin.path != pinPage(page)?.path { return .open(pin) }
            if let image, image.host?.lowercased() == "i.pinimg.com" {
                return pinPage(page) == nil ? .open(image) : originalOrCurrent(image)
            }
            return .unavailable
        }
        // Chromium may omit the document URL but still expose the CDN image.
        if page == nil, let image, image.host?.lowercased() == "i.pinimg.com" { return .open(image) }
        if GalleryDetailRoute.supports(page) {
            if let detail = GalleryDetailRoute.detail(links.link, from: page) { return .open(detail) }
            if let image, GalleryDetailRoute.isDetail(page) || OriginalImageURL.isKnownImage(image) {
                return originalOrCurrent(image)
            }
        }
        if !captureFailed && !links.overlaid { return .capture }
        if let image { return .open(image) }
        if let direct = imageURL(links.link, page: page) { return .open(direct) }
        return .unavailable
    }

    private static func originalOrCurrent(_ image: URL) -> Self {
        guard let candidate = OriginalImageURL.candidate(for: image), candidate != image else {
            return .open(image)
        }
        return .preferOriginal(candidate, fallback: image)
    }

    private static func pinterestHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "pinterest.com" || host.hasSuffix(".pinterest.com")
    }

    private static func web(_ url: URL?) -> URLComponents? {
        guard let url, url.absoluteString.utf8.count <= 8192,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443, let host = parts.host?.lowercased(),
              host.contains("."), !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              host.last?.isLetter == true, !host.contains(":") else { return nil }
        return parts
    }

    private static func pinPage(_ url: URL?) -> URL? {
        guard var parts = web(url), pinterestHost(parts.host) else { return nil }
        let path = parts.percentEncodedPath.split(separator: "/")
        guard path.count == 2, path[0] == "pin", (1...30).contains(path[1].count),
              path[1].utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        parts.path = "/pin/\(path[1])/"
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }

    private static func imageURL(_ candidate: URL?, page: URL?, fromImage: Bool = false) -> URL? {
        guard var parts = web(candidate), let candidate else { return nil }
        if !["jpg", "jpeg", "png", "gif", "webp", "avif", "heic", "tif", "tiff"]
            .contains(candidate.pathExtension.lowercased()) {
            // A signed, extensionless AXImage can still be opened unchanged in
            // its browser. Only a recognized public variant can start a probe.
            var pathOnly = parts
            pathOnly.query = nil
            guard fromImage, let url = pathOnly.url, OriginalImageURL.isKnownImage(url) else { return nil }
        }
        parts.fragment = nil
        if let page, parts.host?.lowercased() == page.host?.lowercased(), parts.path == page.path { return nil }
        return parts.url
    }
}
