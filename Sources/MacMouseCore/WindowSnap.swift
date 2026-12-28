import CoreGraphics
import Foundation

/// One right-button drag, measured in global display points. No timer is owned
/// here. The overlay can sample the last pointer again at pendingDeadline.
public struct WindowSnap: Sendable {
    private enum Phase: Sendable {
        case tracking
        case waiting(at: CGPoint, until: TimeInterval)
        case snapped(at: CGPoint)
        case released
    }

    private let origin: CGPoint
    private let window: CGRect
    private var phase: Phase
    public let threshold: CGFloat
    public var upperThreshold: CGFloat { threshold + 48 }

    public var isSnapped: Bool {
        if case .snapped = phase { return true }
        return false
    }

    /// Absolute system uptime in seconds. Nil also cancels an earlier deadline.
    public var pendingDeadline: TimeInterval? {
        if case .waiting(_, let deadline) = phase { return deadline }
        return nil
    }

    public init(origin: CGPoint, window: CGRect) {
        self.origin = origin
        self.window = window
        threshold = min(110, max(55, min(window.width, window.height) * 0.12))
        phase = !window.isInfinite && !window.isEmpty && window.contains(origin) ? .tracking : .released
    }

    @discardableResult
    public mutating func update(to point: CGPoint, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if case .released = phase { return false }
        guard window.contains(point) else {
            phase = .released
            return false
        }
        if case .snapped(let pivot) = phase {
            // Deliberately pulling out of a snap should keep the rest of this
            // drag free, even if the pointer returns to the same size.
            if hypot(point.x - pivot.x, point.y - pivot.y) >= 24 { phase = .released }
            return isSnapped
        }

        let distance = hypot(point.x - origin.x, point.y - origin.y)
        guard (threshold...upperThreshold).contains(distance) else {
            phase = .tracking
            return false
        }
        if case .waiting(let pivot, let deadline) = phase,
           hypot(point.x - pivot.x, point.y - pivot.y) <= 4 {
            if now >= deadline { phase = .snapped(at: point) }
        } else {
            phase = .waiting(at: point, until: now + 0.160)
        }
        return isSnapped
    }
}
