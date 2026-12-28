import AppKit
import MacMouseCore

/// A web collection never copies via ⌘C, injects JavaScript or fetches a URL.
/// An image is the visible portion of an AXImage in the original page window.
enum BrowserBasketSelection {
    enum Content: Sendable {
        case text(String)
        case image(Data)
    }

    enum Failure: String, LocalizedError {
        case changed = "浏览器窗口或选区已变化，请重新双击右键。"
        case unavailable = "请在网页中选中文字，或指向图片再双击右键。页面未提供图片时可框选截图。"
        case protected = "已跳过受保护的网页内容。"
        case permission = "收集网页图片需要截屏权限。请在「通用」中允许截屏与录屏。"
        case image = "无法收集这张网页图片，请尝试框选截图。"

        var errorDescription: String? { rawValue }
    }

    @MainActor
    static func read(_ target: BasketRightClick.Target) async throws -> Content {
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
        switch try await resolve() {
        case .text(let text):
            return .text(text)
        case .protected:
            throw Failure.protected
        case .unavailable:
            throw Failure.unavailable
        case .image(let frame):
            guard CGPreflightScreenCaptureAccess() else { throw Failure.permission }
            guard let area = TextCaptureGeometry.imageRegion(frame, at: point, window: window.frame)
            else { throw Failure.image }
            let png: Data
            do { png = try await RegionCapture.browserImage(in: area, window: window) }
            catch { throw Failure.image }
            // Drop the result if the page scrolled or switched during capture.
            guard case .image(let current) = try await resolve(), current == frame else { throw Failure.changed }
            return .image(png)
        }
    }
}
