import Foundation

/// A hint for a single, user-selected image. The caller must verify availability
/// before opening a different URL. Never forward a query or fragment to a probe.
enum OriginalImageURL {
    static func candidate(for current: URL) -> URL? {
        guard let image = identify(current), image.isVariant else { return nil }
        return image.original
    }

    /// Some CDNs, notably Unsplash, use photo identifiers without a file extension.
    static func isKnownImage(_ url: URL) -> Bool { identify(url) != nil }

    private static func identify(_ url: URL) -> (original: URL, isVariant: Bool)? {
        guard url.baseURL == nil, url.absoluteString.utf8.count <= 8192,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443, let host = parts.percentEncodedHost?.lowercased(),
              let original = originalPath(host: host, path: parts.percentEncodedPath) else { return nil }

        var resized = original != parts.percentEncodedPath
        if let query = parts.percentEncodedQuery {
            guard ["images.unsplash.com", "images.pexels.com", "cdn.dribbble.com"].contains(host),
                  query.utf8.count <= 2048 else { return nil }
            for item in query.split(separator: "&", omittingEmptySubsequences: false) {
                // Known public image-processing parameters only. Reject an entire
                // signed or opaque URL, even if it also contains a valid size.
                if item.wholeMatch(of: /(?:w|h|q|dpr)=[0-9]{1,5}(?:\.[0-9]{1,2})?/) != nil ||
                    item.wholeMatch(of: /resize=[0-9]{1,5}x[0-9]{0,5}|compress=[01]/) != nil ||
                    item.wholeMatch(of: /auto=(?:format|compress|compress,format)|fm=(?:jpg|webp|avif|png)/) != nil {
                    resized = true
                } else if item.wholeMatch(of: /(?:fit|crop|cs|vertical)=[a-zA-Z,-]{1,40}/) == nil,
                          !(host == "images.unsplash.com" && item.wholeMatch(of: /ix(?:lib|id)=[A-Za-z0-9_.-]{1,512}(?:%3[Dd]|=){0,2}/) != nil) {
                    return nil
                }
            }
        }
        guard let result = URL(string: "https://\(host)\(original)", encodingInvalidCharacters: false) else { return nil }
        return (result, resized)
    }

    private static func originalPath(host: String, path: String) -> String? {
        // Match the entire encoded path, including directories, to exclude
        // traversal, alternate routes, action endpoints and encoded separators.
        switch host {
        case "i.pinimg.com":
            guard let m = path.wholeMatch(of: #//(?:[1-9][0-9]{1,3}x|originals)((?:/[a-fA-F0-9]{2}){3}/[a-zA-Z0-9_-]+\.(?:jpg|jpeg|png|webp|gif|avif))/#) else { return nil }
            return "/originals\(m.1)"
        case "images.unsplash.com":
            return path.wholeMatch(of: #//photo-[0-9]{8,16}-[a-zA-Z0-9_-]{6,64}/#) == nil ? nil : path
        case "images.pexels.com":
            return path.wholeMatch(of: #//photos/[0-9]+/pexels-[a-zA-Z0-9_-]+\.(?:jpeg|jpg|png)/#) == nil ? nil : path
        case "gd-hbimg.huaban.com", "hbimg.huaban.com", "hbimg.huabanimg.com":
            guard let m = path.wholeMatch(of: #/(/[a-f0-9]{40,64}-[a-f0-9]{1,16})(?:_fw[0-9]{2,4}(?:webp|avif)?)?/#) else { return nil }
            return String(m.1)
        case "cdn.dribbble.com":
            return path.wholeMatch(of: #//(?:userupload/[0-9]+/file|users/[0-9]+/screenshots/[0-9]+/media)/[a-zA-Z0-9_-]+\.(?:png|jpg|gif|webp)/#) == nil ? nil : path
        case "mir-s3-cdn-cf.behance.net":
            guard let m = path.wholeMatch(of: #//project_modules/(?:source|max_[0-9]+|[0-9]+|fs)/([a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9_-]+)?\.(?:jpg|png|gif|webp))/#) else { return nil }
            return "/project_modules/source/\(m.1)"
        case "m.media-amazon.com", "images-na.ssl-images-amazon.com":
            guard let m = path.wholeMatch(of: #//images/I/([a-zA-Z0-9+-]+)(?:\._[A-Z0-9_,]+_)?\.(jpg|png|jpeg)/#) else { return nil }
            return "/images/I/\(m.1).\(m.2)"
        case "i.etsystatic.com":
            guard let m = path.wholeMatch(of: #/(/[0-9]+/r/il/[a-zA-Z0-9]+/[0-9]+/il_)(?:fullxfull|[0-9]+x(?:[0-9]+|N))(\.[a-zA-Z0-9_-]+\.(?:jpg|jpeg|png))/#) else { return nil }
            return "\(m.1)fullxfull\(m.2)"
        case "img.alicdn.com", "gw.alicdn.com":
            guard let m = path.wholeMatch(of: #/(/(?:bao/uploaded|imgextra)/i[1-4]/[0-9]+/[a-zA-Z0-9_!-]+\.(?:jpg|jpeg|png))(?:_[0-9]+x[0-9]+(?:q[0-9]+)?\.(?:jpg|png))?(?:_\.(?:webp|avif))?/#) else { return nil }
            return String(m.1)
        case let h where h.wholeMatch(of: /img1[0-4]\.360buyimg\.com/) != nil:
            guard let m = path.wholeMatch(of: #//n[0-9]+/(?:s[0-9]+x[0-9]+_)?(jfs/(?:[a-zA-Z0-9_-]+/){1,10}[a-zA-Z0-9_-]+\.(?:jpg|jpeg|png))(?:\.(?:webp|avif))?/#) else { return nil }
            return "/n0/\(m.1)"
        default:
            return nil
        }
    }
}
