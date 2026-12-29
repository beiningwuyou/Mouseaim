import AppKit
import MacMouseCore

/// The only lookup outside the browser is a bounded check of a known CDN
/// variant after the user targets an image. Navigation never adds a basket item.
enum BrowserBasketSelection {
    enum Content: Sendable {
        case text(String)
        case image(Data)
    }

    enum Destination: String, Sendable {
        case page = "已打开图片页，本次未加入中转站。"
        case original = "已打开原图链接，本次未加入中转站。"
        case fallback = "原图暂不可用，已打开当前图片。"
    }

    enum Outcome: Sendable {
        case collected(Content)
        case opened(Destination)
    }

    enum Failure: String, LocalizedError {
        case noPage = "未找到可靠的图片地址。请用浏览器右键菜单操作。"
        case open = "图片页未能打开。请用浏览器右键菜单操作。"
        case changed = "浏览器窗口或选区已变化，请重新双击右键。"
        case unavailable = "未识别到独立图片或选文。可长按右键框选图片。"
        case protected = "已跳过受保护的网页内容。"
        case permission = "收集网页图片需要截屏权限。请在「通用」中允许截屏与录屏。"
        case image = "无法收集这张网页图片，请尝试框选截图。"

        var errorDescription: String? { rawValue }
    }

    @MainActor
    static func read(_ target: BasketRightClick.Target) async throws -> Outcome {
        guard let point = target.browserPoint, let window = CaptureWindow.at(point),
              window.pid == target.pid, target.window == 0 || Int(window.id) == target.window
        else { throw Failure.changed }
        func resolve() async throws -> TranslationTarget {
            let hit = await TranslationTarget.resolve(at: point, frontPID: target.pid, webOnly: true)
            try Task.checkCancellation()
            guard let current = CaptureWindow.at(point), current.id == window.id,
                  current.pid == window.pid, current.frame == window.frame else { throw Failure.changed }
            return hit
        }
        return try await process(resolve: resolve, capture: { hit in
            guard CGPreflightScreenCaptureAccess() else { throw Failure.permission }
            switch hit {
            case .webImage(let frame, _):
                guard let area = TextCaptureGeometry.imageRegion(frame, at: point, window: window.frame)
                else { throw Failure.image }
                return try await RegionCapture.browserImage(in: area, window: window)
            case .webSurface(let surface):
                guard let sample = surface.sample(at: point, in: window.frame),
                      let png = try await RegionCapture.browserThumbnail(in: sample, window: window, at: point)
                else { throw Failure.unavailable }
                return png
            default: throw Failure.unavailable
            }
        }, open: { url in
            guard let browser = NSWorkspace.shared.frontmostApplication,
                  browser.processIdentifier == target.pid, !browser.isTerminated,
                  BrowserFamily.match(browser.bundleIdentifier) != nil, let bundle = browser.bundleURL
            else { throw Failure.changed }
            let options = NSWorkspace.OpenConfiguration()
            options.activates = false
            options.addsToRecentItems = false
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: bundle, configuration: options)
            } catch { throw Failure.open }
        })
    }

    @MainActor
    static func process(resolve: () async throws -> TranslationTarget,
                        capture: (TranslationTarget) async throws -> Data,
                        verifyOriginal: (URL) async -> Bool = OriginalImageProbe.available,
                        open: (URL) async throws -> Void) async throws -> Outcome {
        try Task.checkCancellation()
        let hit = try await resolve()
        let links: WebImageLinks
        let hasImage: Bool
        switch hit {
        case .text(let text): return .collected(.text(text))
        case .protected: throw Failure.protected
        case .unavailable, .image: throw Failure.unavailable
        case .webSurface(let surface): links = surface.links; hasImage = false
        case .webImage(_, let metadata): links = metadata; hasImage = true
        }

        // Reject a scrolled page, different image under the same coordinates,
        // switched tab, or cancelled collection before publishing or navigating.
        func recheck() async throws {
            try Task.checkCancellation()
            guard try await resolve() == hit else { throw Failure.changed }
            try Task.checkCancellation()
        }

        func openPage(_ url: URL, as destination: Destination = .page) async throws -> Outcome {
            try await recheck()
            try await open(url)
            return .opened(destination)
        }

        switch BrowserImageRoute.decide(links, hasImage: hasImage) {
        case .open(let url): return try await openPage(url)
        case .preferOriginal(let original, let current):
            // Recheck after the network wait, including before falling back.
            if await verifyOriginal(original) {
                do { return try await openPage(original, as: .original) }
                catch Failure.open { /* The browser rejected this URL. */ }
            }
            return try await openPage(current, as: .fallback)
        case .unavailable: throw Failure.noPage
        case .capture: break
        }
        let png: Data
        do {
            png = try await capture(hit)
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            if let failure = error as? Failure, failure == .protected || failure == .changed { throw failure }
            guard case .open(let url) = BrowserImageRoute.decide(links, hasImage: hasImage, captureFailed: true)
            else { throw (error as? Failure) ?? Failure.image }
            return try await openPage(url)
        }
        try await recheck()
        return .collected(.image(png))
    }
}
