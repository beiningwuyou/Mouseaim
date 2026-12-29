import Foundation

/// Check only a derived CDN URL, never an arbitrary href or the page itself.
/// A range GET catches CDNs that report a successful HEAD for an HTML error.
/// Stop after the header even if the server ignores Range and sends a full 200.
enum OriginalImageProbe {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    static func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        request.httpShouldHandleCookies = false
        request.setValue("bytes=0-31", forHTTPHeaderField: "Range")
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }

    static func available(_ url: URL) async -> Bool {
        guard !Task.isCancelled, url.query == nil, url.fragment == nil,
              OriginalImageURL.isKnownImage(url) else { return false }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 2.5
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request(for: url))
            defer { bytes.task.cancel() }
            guard let response = response as? HTTPURLResponse, accepts(response, for: url) else { return false }
            var prefix = [UInt8]()
            for try await byte in bytes.prefix(32) {
                try Task.checkCancellation()
                prefix.append(byte)
            }
            return !Task.isCancelled && isImage(prefix)
        } catch {
            return false
        }
    }

    static func accepts(_ response: HTTPURLResponse, for url: URL) -> Bool {
        guard response.url == url, response.statusCode == 200 || response.statusCode == 206,
              response.mimeType?.lowercased().hasPrefix("image/") == true,
              response.value(forHTTPHeaderField: "Content-Disposition")?.lowercased().contains("attachment") != true,
              response.expectedContentLength != 0 else { return false }
        return response.statusCode == 200 ||
            response.value(forHTTPHeaderField: "Content-Range")?.lowercased().hasPrefix("bytes 0-") == true
    }

    static func isImage(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 12 else { return false }
        if bytes.starts(with: [0xff, 0xd8, 0xff]) ||
            bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) ||
            bytes.starts(with: "GIF87a".utf8) || bytes.starts(with: "GIF89a".utf8) ||
            bytes.starts(with: [0x49, 0x49, 42, 0]) || bytes.starts(with: [0x4d, 0x4d, 0, 42]) {
            return true
        }
        let format = String(decoding: bytes[8..<12], as: UTF8.self)
        if bytes.starts(with: "RIFF".utf8) { return format == "WEBP" }
        return bytes[4..<8].elementsEqual("ftyp".utf8) && ["avif", "avis", "heic", "heix", "mif1"].contains(format)
    }
}
