import AppKit
import MacMouseCore

/// The native context menu opens on mouse-down, before macOS knows whether
/// there will be a second press. Only defer short clicks at a collection source.
@MainActor
final class BasketRightClick {
    enum Source: Equatable {
        case finder, photos, browser, pins([UUID])

        init?(app: String?) {
            switch app?.lowercased() {
            case "com.apple.finder": self = .finder
            case "com.apple.photos": self = .photos
            default:
                guard BrowserFamily.match(app) != nil else { return nil }
                self = .browser
            }
        }

        /// A Finder desktop icon window also belongs to Finder. Only query that one
        /// window when different settings require distinguishing it from a folder.
        func allowed(in sources: Set<BasketSource>, finderLayer: () -> Int?) -> Bool {
            switch self {
            case .browser: return sources.contains(.browser)
            case .photos: return sources.contains(.photos)
            case .pins: return sources.contains(.pins)
            case .finder:
                let folder = sources.contains(.finder), desktop = sources.contains(.desktop)
                guard folder != desktop else { return folder }
                guard let layer = finderLayer() else { return false }
                if layer == NSWindow.Level.normal.rawValue { return folder }
                return desktop && (layer == Int(CGWindowLevelForKey(.desktopIconWindow))
                    || layer == Int(CGWindowLevelForKey(.desktopWindow)))
            }
        }
    }

    struct Target: Equatable {
        let source: Source
        let pid: pid_t
        let window: Int
        var browserPoint: CGPoint? = nil
    }

    /// A side-button trigger is a single short press. Consume a cancelled up as
    /// well, so a drag can neither collect an item nor execute the side key.
    struct ShortcutPress {
        let button: MouseButtonID
        let target: Target
        let point: CGPoint
        let time: Double
        let keyCount: UInt32
        private let tolerance = 5.0
        var cancelled = false

        static let modifiers: CGEventFlags = [.maskControl, .maskCommand, .maskAlternate, .maskShift]

        static func matches(_ button: MouseButtonID, flags: CGEventFlags, preferences: MacMousePreferences) -> Bool {
            flags.intersection(modifiers).isEmpty && button == preferences.collectButton.button
        }

        mutating func moved(to current: CGPoint) {
            if hypot(current.x - point.x, current.y - point.y) > tolerance { cancelled = true }
        }

        func finish(at current: CGPoint, time now: Double, keyCount keys: UInt32, pid: pid_t?,
                    flags: CGEventFlags, preferences: MacMousePreferences) -> Target? {
            guard !cancelled, pid == target.pid, keys == keyCount, (0...0.6).contains(now - time),
                  hypot(current.x - point.x, current.y - point.y) <= tolerance,
                  Self.matches(button, flags: flags, preferences: preferences) else { return nil }
            var result = target
            if result.source == .browser { result.browserPoint = point }
            return result
        }
    }

    private struct Press {
        let target: Target
        let point: Point2D
        let time: TimeInterval
        let deadline: TimeInterval
        let keyCount: UInt32
        let input: SecondaryClickSource
        let second: Bool
    }

    var onCollect: ((Target) -> Void)?
    var onSingle: ((Target, Point2D) -> Void)?
    private var down: Press?
    private var waiting: Press?
    private var timeout: Task<Void, Never>?
    private var tolerance = 5.0

    func start(_ target: Target?, at point: Point2D, time: TimeInterval, interval: TimeInterval,
               keyCount: UInt32, input: SecondaryClickSource = .mouse, tolerance: Double = 5) {
        let first = waiting
        cancel()
        guard let target else { return }
        self.tolerance = tolerance
        let second = first.map {
            $0.input == input && $0.target == target && $0.keyCount == keyCount && $0.time <= time &&
            time <= $0.deadline && point.distance(to: $0.point) <= tolerance
        } ?? false
        down = Press(target: target, point: point, time: time, deadline: time + interval,
                     keyCount: keyCount, input: input, second: second)
    }

    /// The gesture engine already resolved hold, capture and drag. Only take
    /// ownership of the replay for a stationary press that is still a click.
    func resolve(_ outputs: inout [GestureEngineOutput], before: MouseGestureEngine.State,
                 at point: Point2D, time: TimeInterval, pid: pid_t?, keyCount: UInt32) {
        let replay = GestureEngineOutput.replayNativeClick(button: .right, location: point)
        guard case .pressed(.right, _, _, _, _, _) = before, let index = outputs.firstIndex(of: replay),
              finish(at: point, time: time, pid: pid, keyCount: keyCount) else {
            cancel()
            return
        }
        outputs.remove(at: index)
    }

    private func finish(at point: Point2D, time: TimeInterval, pid: pid_t?, keyCount: UInt32) -> Bool {
        guard let press = down else { return false }
        down = nil
        guard press.target.pid == pid else { return true }
        guard press.point.distance(to: point) <= tolerance, press.keyCount == keyCount,
              time >= press.time, time < press.deadline else { return false }
        if press.second {
            var target = press.target
            if target.source == .browser {
                target.browserPoint = CGPoint(x: press.point.x, y: press.point.y)
            }
            onCollect?(target)
        } else {
            waiting = press
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(press.deadline - time)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.deliverSingle()
            }
        }
        return true
    }

    /// Moving toward a menu already rules out a second click in the same place.
    func moved(to point: CGPoint) {
        if let waiting, hypot(point.x - waiting.point.x, point.y - waiting.point.y) > tolerance {
            deliverSingle()
        }
    }

    func cancel() {
        timeout?.cancel()
        timeout = nil
        down = nil
        waiting = nil
    }

    private func deliverSingle() {
        guard let first = waiting else { return }
        cancel()
        onSingle?(first.target, first.point)
    }
}
