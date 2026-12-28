import Foundation

public enum DesktopSwipePhase: UInt32, Equatable, Sendable {
    case began = 1
    case changed = 2
    case ended = 4
    case cancelled = 8
}

/// Positive distance moves the contents right, revealing the desktop to the left.
/// Keep this independent of event rate. The trial view and the actual Dock use
/// the same commit/cancel criteria, even if movement pauses before release.
public struct DesktopSwipeMotion: Sendable {
    private var samples: [(time: Double, distance: Double)] = []
    private var distance: Double = 0
    private let travel: Double
    public private(set) var velocity: Double = 0
    public var progress: Double { max(-0.99, min(0.99, distance / travel)) }

    /// One desktop of movement at 100% is one display width plus the gap.
    /// Freeze the mapping at mouse down even if the pointer crosses monitors.
    public init(pageWidth: Double = 1440, speedPercent: Int = 100) {
        let speed = Double(min(200, max(40, speedPercent))) / 100
        travel = max(1, pageWidth) / speed
    }

    /// Pages per second. Never turn a pause or pullback into a forward fling.
    public var releaseVelocity: Double {
        guard velocity * progress > 0 else { return 0 }
        return min(0.9, max(-0.9, velocity))
    }

    public var shouldSwitch: Bool {
        let moved = abs(progress)
        guard moved >= 0.10 else { return false }
        if velocity * progress < 0, abs(velocity) > 0.45, moved < 0.5 { return false }
        return moved >= 0.25 || (velocity * progress > 0 && abs(velocity) >= 1.0)
    }

    @discardableResult
    public mutating func update(displacement: Double, time: Double) -> Double {
        distance = displacement
        samples.removeAll { time - $0.time > 0.085 }
        if let first = samples.first, time - first.time > 0.003 {
            velocity = (distance - first.distance) / travel / (time - first.time)
        } else {
            velocity = 0
        }
        if let last = samples.last, time - last.time < 0.004 {
            return progress
        }
        samples.append((time, displacement))
        return progress
    }
}

/// A suppressed drag can keep returning the same absolute cursor position,
/// particularly at a screen edge. Use hardware deltas throughout that drag.
public struct DesktopDragTracker {
    private let origin: Point2D
    private var sum = Point2D(x: 0, y: 0)
    private var useDeltas: Bool?

    public init(origin: Point2D) { self.origin = origin }

    public mutating func move(location: Point2D, dx: Double, dy: Double) -> Point2D {
        if useDeltas == nil {
            if dx != 0 || dy != 0 { useDeltas = true }
            else if location != origin { useDeltas = false }
        }
        sum.x += dx
        sum.y += dy
        return release(location: location)
    }

    public func release(location: Point2D) -> Point2D {
        guard useDeltas == true else { return location }
        return Point2D(x: origin.x + sum.x, y: origin.y + sum.y)
    }
}
