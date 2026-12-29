import Foundation

public struct ScrollInput: Equatable, Sendable {
    public var deltaY: Double
    public var deltaX: Double
    public var isContinuous: Bool

    public init(deltaY: Double, deltaX: Double = 0, isContinuous: Bool) {
        self.deltaY = deltaY
        self.deltaX = deltaX
        self.isContinuous = isContinuous
    }
}

public enum ScrollDecision: Equatable, Sendable {
    /// Leave event untouched (trackpad / continuous scroll, paused, or disabled by app rule).
    case passThrough
    /// Consume original discrete tick and emit immediate pixel delta (smooth disabled, flip/speed applied).
    case emitImmediate(pixelDeltaY: Double, pixelDeltaX: Double)
    /// Consume original discrete tick and accumulate into smooth interpolation queue.
    case enqueueSmooth
}

/// Smooth mouse wheel physics engine that never interferes with continuous trackpad scrolling.
public final class SmoothScrollEngine: @unchecked Sendable {
    public private(set) var pendingY: Double = 0
    public private(set) var pendingX: Double = 0

    public var isAnimating: Bool {
        abs(pendingY) >= 0.1 || abs(pendingX) >= 0.1
    }

    public init() {}

    public func ingest(
        _ input: ScrollInput,
        config: MacMouseConfiguration,
        appContext: AppExecutionContext
    ) -> ScrollDecision {
        guard config.preferences.enabled else { return .passThrough }
        // Never interfere with continuous trackpad / Magic Mouse scrolling.
        guard !input.isContinuous else { return .passThrough }

        if let rule = config.resolveRule(bundleIdentifier: appContext.bundleIdentifier, appName: appContext.appName),
           rule.scrollEnabled == false {
            return .passThrough
        }

        let speedFactor = max(0.1, Double(config.preferences.scrollSpeed) / 50.0)
        let directionSign = config.preferences.reverseScroll ? -1.0 : 1.0
        // Each discrete mouse wheel notch maps cleanly to ~28px at 50% speed.
        let baseStep = 28.0 * speedFactor * directionSign
        let targetY = input.deltaY * baseStep
        let targetX = input.deltaX * baseStep

        if !config.preferences.smoothScroll {
            if !config.preferences.reverseScroll && config.preferences.scrollSpeed == 50 {
                return .passThrough
            }
            return .emitImmediate(pixelDeltaY: targetY, pixelDeltaX: targetX)
        }

        // If user reverses direction abruptly, damp opposite momentum immediately for crisp feel.
        if (pendingY > 0 && targetY < 0) || (pendingY < 0 && targetY > 0) {
            pendingY = 0
        }
        if (pendingX > 0 && targetX < 0) || (pendingX < 0 && targetX > 0) {
            pendingX = 0
        }

        pendingY += targetY
        pendingX += targetX
        return .enqueueSmooth
    }

    /// Advances smooth scrolling by one frame tick (e.g. 60Hz/120Hz) and returns the pixel delta to emit.
    public func step(inertia: Int) -> (deltaY: Double, deltaX: Double)? {
        guard isAnimating else {
            pendingY = 0
            pendingX = 0
            return nil
        }
        let clampedInertia = Double(min(100, max(0, inertia)))
        // Higher inertia => smaller fraction consumed per frame => longer smooth glide.
        let alpha = max(0.06, 0.42 - clampedInertia * 0.0034)
        let stepY = pendingY * alpha
        let stepX = pendingX * alpha
        pendingY -= stepY
        pendingX -= stepX

        if abs(pendingY) < 0.08 { pendingY = 0 }
        if abs(pendingX) < 0.08 { pendingX = 0 }
        return (stepY, stepX)
    }

    public func reset() {
        pendingY = 0
        pendingX = 0
    }
}
