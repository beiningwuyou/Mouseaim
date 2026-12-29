import Foundation

public enum BasketSource: String, CaseIterable, Codable, Sendable {
    case finder, desktop, photos, browser, pins

    public var title: String {
        switch self {
        case .finder: "访达"
        case .desktop: "桌面"
        case .photos: "照片"
        case .browser: "浏览器"
        case .pins: "桌面贴图"
        }
    }
}

public enum BasketDragButton: String, Codable, Sendable {
    case off, back, front

    public var button: MouseButtonID? {
        switch self {
        case .off: nil
        case .back: .back
        case .front: .front
        }
    }
}

extension MacMouseConfiguration {
    public var monitorsBasketClicks: Bool {
        preferences.enabled && preferences.fileBasketEnabled
            && !preferences.collectionSources.isEmpty
            && (preferences.doubleRightClickToCollect
                || preferences.collectButton != .off || rules.contains { $0.doubleRightClickToCollect == true })
    }

    public var monitorsBasketDrags: Bool {
        preferences.enabled && preferences.fileBasketEnabled
            && (preferences.shakeToShowBasket || preferences.basketDragButton != .off)
    }
}

/// Count deliberate horizontal reversals, not the number of samples. A slow
/// correction, a normal diagonal drag, or tiny hand tremors must not open a panel.
public struct BasketDragGesture: Sendable {
    private var anchor: Point2D
    private var lastTurn: TimeInterval
    private var direction = 0
    private var reversals = 0
    private var fired = false

    public init(origin: Point2D, time: TimeInterval) {
        anchor = origin
        lastTurn = time
    }

    public mutating func update(_ point: Point2D, time: TimeInterval) -> Bool {
        guard !fired else { return false }
        let dx = point.x - anchor.x
        if time - lastTurn > 0.30 || time < lastTurn || abs(point.y - anchor.y) > 55 {
            self = Self(origin: point, time: time)
            return false
        }
        if direction != 0 && dx * Double(direction) >= 0 {
            anchor = point
            return false
        }
        guard abs(dx) >= 24 else { return false }
        if direction != 0 { reversals += 1 }
        direction = dx > 0 ? 1 : -1
        lastTurn = time
        anchor = point
        fired = reversals >= 3
        return fired
    }
}
