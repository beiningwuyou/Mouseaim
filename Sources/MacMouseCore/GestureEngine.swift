import Foundation

public struct Point2D: Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public func distance(to other: Point2D) -> Double {
        hypot(other.x - x, other.y - y)
    }
}

public struct Rect2D: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var minY: Double { y }
    public var maxY: Double { y + height }

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public enum RadialWheelMath {
    public static let defaultPanelDiameter: Double = 360.0
    public static let directionRadius = 118.0
    public static let directionDiameter = 76.0
    public static func radius(_ count: Int) -> Double { count > 8 ? 126 : directionRadius }

    /// Editor drags must start and finish on actual buttons. Unlike the
    /// long-press gesture, releasing in a gap must never select a sector.
    public static func editorSlot(at point: Point2D, count: Int = 8) -> Int? {
        let mid = defaultPanelDiameter / 2
        return (0..<count).first { i in
            let angle = Double(i) * 2 * .pi / Double(count)
            let center = Point2D(x: mid + radius(count) * sin(angle), y: mid - radius(count) * cos(angle))
            return point.distance(to: center) <= directionDiameter / 2
        }
    }
    public static let utilityIDs = ["snip", "record", "commands", "clipboard", "ai"]
    public static let utilityWidth = 68.0
    public static let utilityHeight = 64.0
    public static let utilityTop = 184.0
    public static let standaloneUtilityTop = 18.0

    /// Clamps the radial panel's screen center (in CG top-left coordinates) so the panel stays inside `visibleBounds`.
    /// Both the floating NSPanel frame and the gesture angle/deadzone math share this exact clamped center.
    public static func clampedPanelCenter(
        origin: Point2D,
        panelDiameter: Double = defaultPanelDiameter,
        visibleBounds: Rect2D?,
        margin: Double = 8.0,
        layout: PanelLayout? = nil
    ) -> Point2D {
        guard let bounds = visibleBounds else { return origin }
        let wheel = layout?.hasWheel ?? true
        let count = layout?.tools.count ?? utilityIDs.count
        guard wheel || count > 0 else { return origin }
        let radius = wheel ? panelDiameter / 2 : 0
        let halfWidth = max(radius, Double(count) * utilityWidth / 2)
        let top = wheel ? -radius : standaloneUtilityTop
        let toolsTop = wheel ? utilityTop : standaloneUtilityTop
        let bottom = count == 0 ? radius : max(radius, toolsTop + utilityHeight)
        let minX = bounds.minX + margin + halfWidth
        let maxX = bounds.maxX - margin - halfWidth
        let minY = bounds.minY + margin - top
        let maxY = bounds.maxY - margin - bottom
        var y = origin.y
        if !wheel, y > maxY {
            // Mirror a standalone bar above the press instead of putting an action under it.
            y -= top + bottom
        }
        return Point2D(
            x: minX <= maxX ? min(max(origin.x, minX), maxX) : (minX + maxX) / 2,
            y: minY <= maxY ? min(max(y, minY), maxY) : (minY + maxY) / 2
        )
    }

    /// Browser and per-app toolbars start immediately after the last wheel direction.
    public static func actionIndex(from panelCenter: Point2D, to current: Point2D,
                                   layout: PanelLayout? = nil) -> Int? {
        let dx = current.x - panelCenter.x
        let dy = current.y - panelCenter.y
        let wheel = layout?.hasWheel ?? true
        let count = layout?.tools.count ?? utilityIDs.count
        let top = wheel ? utilityTop : standaloneUtilityTop
        let half = Double(count) * utilityWidth / 2
        if count > 0, (top..<(top + utilityHeight)).contains(dy), (-half..<half).contains(dx) {
            return (layout?.slots.count ?? 8) + min(count - 1, Int((dx + half) / utilityWidth))
        }
        guard wheel else { return nil }
        // Vacated tool positions and overshooting the strip must not fire a lower sector.
        let fullHalf = Double(PanelLayout.maxWheelTools) * utilityWidth / 2
        if dy >= utilityTop + utilityHeight, abs(dx) <= fullHalf { return nil }
        if dy >= utilityTop, (-fullHalf..<fullHalf).contains(dx) { return nil }
        let directions = layout?.slots.count ?? 8
        if directions > 8, hypot(dx, dy) > defaultPanelDiameter / 2 { return nil }
        guard let slot = slotIndex(from: panelCenter, to: current, directions: directions) else { return nil }
        if let layout {
            guard layout.slots.indices.contains(slot), layout.slots[slot] != "none" else { return nil }
        }
        return slot
    }

    /// Calculates the radial wheel slot index (0..7 clockwise from top/12 o'clock)
    /// relative to the panel's actual on-screen center, or `nil` when inside the center cancel zone
    /// or outside the outer ring limit.
    public static func slotIndex(
        from panelCenter: Point2D,
        to current: Point2D,
        panelDiameter: Double = defaultPanelDiameter,
        innerDeadzoneRatio: Double = 0.19,
        outerLimitRatio: Double = 1.6,
        directions: Int = 8
    ) -> Int? {
        let dx = current.x - panelCenter.x
        let dy = current.y - panelCenter.y
        let dist = hypot(dx, dy)
        if dist < panelDiameter * innerDeadzoneRatio {
            return nil
        }
        if dist > panelDiameter * outerLimitRatio {
            return nil
        }
        // Screen coordinates: +x right, +y down -> up is (0, -1), so atan2(dx, -dy) gives 0 at top, +pi/2 at right.
        let angle = atan2(dx, -dy)
        guard directions > 0 else { return nil }
        let sector = Int(floor(angle * Double(directions) / (2 * .pi) + 0.5))
        return ((sector % directions) + directions) % directions
    }
}

public enum GestureEngineOutput: Equatable, Sendable {
    case passThrough
    case consume
    case scheduleHoldTimer(token: UInt64, delayMs: Int)
    case cancelHoldTimer(token: UInt64)
    case executeAction(actionID: String, context: PanelContext)
    case replayNativeClick(button: MouseButtonID, location: Point2D)
    /// Replays a single native mouseDown at `downAt` so a dragged native button (e.g. middle drag)
    /// proceeds natively without turning into an accidental click on mouseUp.
    case beginNativeDrag(button: MouseButtonID, downAt: Point2D)
    case panDelta(dx: Double, dy: Double)
    case spaceSwipe(phase: DesktopSwipePhase, displacement: Double)
    case beginCapture(Point2D)
    /// Keep the overlay open and let the user draw with one finger.
    case continueCaptureWithPrimary
    case setRecordingIntent(Bool)
    case updateCapture(Point2D)
    case finishCapture(Point2D)
    case cancelCapture
    case openRadialPanel(center: Point2D, context: PanelContext)
    case updateRadialPanelHighlight(slotIndex: Int?)
    case closeRadialPanel
}

public struct AppExecutionContext: Equatable, Sendable {
    public var bundleIdentifier: String?
    public var appName: String?

    public init(bundleIdentifier: String? = nil, appName: String? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
    }
}

/// Deterministic mouse gesture state machine enforcing strict click / hold / drag mutex,
/// clamped radial panel coordinates, native drag protection, and cross-app safety.
public final class MouseGestureEngine: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case idle
        case pressed(
            button: MouseButtonID,
            origin: Point2D,
            downMs: Double,
            timerToken: UInt64?,
            context: PanelContext,
            appContext: AppExecutionContext
        )
        case dragging(
            button: MouseButtonID,
            origin: Point2D,
            lastPoint: Point2D,
            mode: String,
            direction: GestureDirection?,
            context: PanelContext,
            appContext: AppExecutionContext
        )
        case holdingPanel(
            button: MouseButtonID,
            origin: Point2D,
            panelCenter: Point2D,
            highlightedSlot: Int?,
            context: PanelContext,
            appContext: AppExecutionContext
        )
        case holdFired(button: MouseButtonID)
        /// A non-panel hold waits for release only when a second action is assigned to up.
        case middleHeld(origin: Point2D, moved: Bool, context: PanelContext, appContext: AppExecutionContext)
        /// A physical mouse hold waits for movement before showing a selection.
        case regionArmed(origin: Point2D, app: AppExecutionContext)
        case selectingRegion(origin: Point2D, app: AppExecutionContext, trackpad: Bool = false)
        /// Native mouseDown has been replayed for a dragged button with `drag == "native"`;
        /// subsequent drags and mouseUp pass through naturally with zero false click.
        case passingThroughNativeDrag(button: MouseButtonID)
        /// Pointer moved past click/hold tolerance while `drag == "none"`; release cancels silently.
        case suppressedAfterMove(button: MouseButtonID)
    }

    public private(set) var state: State = .idle
    private var nextTimerToken: UInt64 = 1
    private var movedBeforeHold = false
    private let holdDragThreshold = 5.0
    private var lastSpaceDisplacement = 0.0
    public private(set) var activePanelLayout: PanelLayout?
    public private(set) var lastReleaseWasHoldUp = false
    private var assignedHoldUp: String?
    // nil means no chord was used. Even two toggles must not turn a stationary
    // chord into a native right click.
    private var captureRecordingIntent: Bool?
    // The matching up can arrive after right release, Esc or an app switch.
    public private(set) var pendingCaptureReleases: Set<MouseButtonID> = []

    private var captureApp: AppExecutionContext? {
        switch state {
        case .regionArmed(_, let app), .selectingRegion(_, let app, _): return app
        default: return nil
        }
    }

    public init() {}

    /// A new secondary press supersedes a lost release, even if the new
    /// press goes straight to macOS without entering handleMouseDown.
    public func beginSecondarySequence() {
        pendingCaptureReleases.remove(.right)
    }

    public func handleMouseDown(
        button: MouseButtonID,
        at point: Point2D,
        nowMs: Double,
        config: MacMouseConfiguration,
        appContext: AppExecutionContext,
        trackNativeClick: Bool = false,
        allowRegion: Bool = true,
        trackpadInput: Bool = false
    ) -> [GestureEngineOutput] {
        // Handle the middle button before its own binding, including a fully
        // native middle click. Leave the right-button gesture and its origin intact.
        if let app = captureApp {
            if button == .right { return [.consume] }
            if button != .middle, config.binding(for: button).isPureNative { return [.passThrough] }
            guard pendingCaptureReleases.insert(button).inserted else { return [.consume] }
            guard appContext == app, config.preferences.enabled else { return cancelCapture() + [.consume] }
            guard button == .middle else { return [.consume] }
            // Only mouse selections use the middle-button recording shortcut.
            if case .selectingRegion(_, _, trackpad: true) = state { return [.consume] }
            let recording = !(captureRecordingIntent ?? false)
            captureRecordingIntent = recording
            if case .selectingRegion = state { return [.setRecordingIntent(recording), .consume] }
            return [.consume]
        }
        // A tap interruption can hide a prior release. Clear the old press
        // after reset(), which may add the interrupted button back.
        defer { pendingCaptureReleases.remove(button) }
        let rule = config.resolvedRule(for: appContext)
        guard rule.gestureEnabled else { return [.passThrough] }
        let panelContext = rule.profile

        let binding = config.binding(for: button)
        let captureAllowed = allowRegion && rule.rightHoldCaptureEnabled
        if !trackNativeClick && (binding.isPureNative ||
            (button == .right && binding.hold == "region" && binding.click == "native" && !captureAllowed)) {
            return [.passThrough]
        }

        var outputs: [GestureEngineOutput] = []
        if state != .idle {
            outputs.append(contentsOf: reset())
        }

        assignedHoldUp = button == .middle && !trackpadInput && binding.holdUp != "none" ? binding.holdUp : nil
        let shouldScheduleHold = assignedHoldUp != nil || (binding.hold != "none" && binding.hold != "native"
            && (binding.hold != "region" || captureAllowed))
        var token: UInt64? = nil
        if shouldScheduleHold {
            token = nextTimerToken
            nextTimerToken &+= 1
            let delay = trackpadInput ? config.preferences.trackpadHoldDelayMs : config.preferences.holdDelayMs
            outputs.append(.scheduleHoldTimer(token: token!, delayMs: delay))
        }

        movedBeforeHold = false
        state = .pressed(
            button: button,
            origin: point,
            downMs: nowMs,
            timerToken: token,
            context: panelContext,
            appContext: appContext
        )
        outputs.append(.consume)
        return outputs
    }

    public func handleMouseMovedOrDragged(
        button: MouseButtonID?,
        at point: Point2D,
        config: MacMouseConfiguration,
        appContext: AppExecutionContext? = nil
    ) -> [GestureEngineOutput] {
        var button = button
        if let held = button, pendingCaptureReleases.contains(held) {
            guard held == .middle, captureApp != nil else { return [.consume] }
            // macOS can attribute a drag to the most recently pressed button.
            button = .right
        }
        switch state {
        case .idle, .passingThroughNativeDrag:
            return [.passThrough]

        case .suppressedAfterMove(let activeButton), .holdFired(let activeButton):
            if let button, button != activeButton { return [.passThrough] }
            return [.consume]

        case .middleHeld(let origin, let moved, let context, let app):
            if let button, button != .middle { return [.passThrough] }
            if let appContext, appContext != app { return reset() + [.consume] }
            if !moved && origin.distance(to: point) >= holdDragThreshold {
                state = .middleHeld(origin: origin, moved: true, context: context, appContext: app)
            }
            return [.consume]

        case .regionArmed(let origin, let app):
            if let button, button != .right { return [.passThrough] }
            if let appContext, appContext != app { return cancelCapture() + [.consume] }
            guard origin.distance(to: point) >= Double(config.preferences.rightDragThreshold) else { return [.consume] }
            state = .selectingRegion(origin: origin, app: app)
            if captureRecordingIntent == true {
                return [.beginCapture(origin), .setRecordingIntent(true), .updateCapture(point), .consume]
            }
            return [.beginCapture(origin), .updateCapture(point), .consume]

        case .selectingRegion(let origin, let app, let trackpad):
            if let button, button != .right { return [.passThrough] }
            if let appContext, appContext != app { return cancelCapture() + [.consume] }
            if trackpad && origin.distance(to: point) < Double(config.preferences.rightDragThreshold) {
                return [.updateCapture(origin), .consume]
            }
            return [.updateCapture(point), .consume]

        case .pressed(let activeButton, let origin, let downMs, let timerToken, let context, let downApp):
            if let button, button != activeButton { return [.passThrough] }
            if let appContext, appContext != downApp {
                return reset() + [.passThrough]
            }

            let binding = config.binding(for: activeButton)
            let dist = origin.distance(to: point)
            let threshold = Double(max(4, config.preferences.dragThresholdPx))

            if binding.drag == "spaces", dist >= 6 {
                let dx = point.x - origin.x
                let horizontal = abs(dx) > abs(point.y - origin.y) * 1.25
                let direction: GestureDirection = dx < 0 ? .left : .right
                let action = binding.action(for: direction)
                let displacement = desktopDisplacement(dx, action: action)
                var outputs: [GestureEngineOutput] = []
                if let timerToken { outputs.append(.cancelHoldTimer(token: timerToken)) }
                // Let diagonal jitter settle. A discrete command needs a longer
                // deliberate drag than the first frame of a desktop preview.
                let diagonal = dist < 16 && abs(abs(dx) - abs(point.y - origin.y)) < dist * 0.25
                if diagonal || (horizontal && displacement == nil && abs(dx) < threshold) {
                    movedBeforeHold = true
                    state = .pressed(button: activeButton, origin: origin, downMs: downMs,
                                     timerToken: nil, context: context, appContext: downApp)
                    return outputs + [.consume]
                }
                guard horizontal, action != "none", action != "native", action != "panel" else {
                    state = .suppressedAfterMove(button: activeButton)
                    return outputs + [.consume]
                }
                if let displacement {
                    state = .dragging(button: activeButton, origin: origin, lastPoint: point,
                                      mode: "spaces", direction: nil, context: context, appContext: downApp)
                    lastSpaceDisplacement = displacement
                    outputs.append(.spaceSwipe(phase: .began, displacement: displacement))
                } else {
                    state = .dragging(button: activeButton, origin: origin, lastPoint: point,
                                      mode: "dirs", direction: direction, context: context, appContext: downApp)
                }
                return outputs + [.consume]
            }

            if binding.drag != "native", binding.drag != "none", binding.drag != "spaces" {
                if let timerToken, dist >= 6, dist < threshold {
                    movedBeforeHold = true
                    state = .pressed(button: activeButton, origin: origin, downMs: downMs,
                                     timerToken: nil, context: context, appContext: downApp)
                    return [.cancelHoldTimer(token: timerToken), .consume]
                }
                guard dist >= threshold else { return [.consume] }

                var outputs: [GestureEngineOutput] = []
                if let timerToken { outputs.append(.cancelHoldTimer(token: timerToken)) }
                var direction: GestureDirection?
                if binding.drag == "pan" {
                    outputs.append(.panDelta(dx: point.x - origin.x, dy: point.y - origin.y))
                } else {
                    direction = dominantDirection(from: origin, to: point)
                }
                state = .dragging(button: activeButton, origin: origin, lastPoint: point,
                                  mode: binding.drag, direction: direction, context: context, appContext: downApp)
                outputs.append(.consume)
                return outputs
            }

            // Use the same drag threshold before and after arming a screenshot.
            let earlyDrag = activeButton == .right && binding.hold == "region"
                ? dist >= Double(config.preferences.rightDragThreshold) : dist > 12
            if (binding.drag == "native" || binding.drag == "none"), earlyDrag {
                var outputs: [GestureEngineOutput] = []
                if let timerToken {
                    outputs.append(.cancelHoldTimer(token: timerToken))
                }
                if binding.drag == "native" && binding.click == "native" {
                    state = .passingThroughNativeDrag(button: activeButton)
                    outputs.append(.beginNativeDrag(button: activeButton, downAt: origin))
                    outputs.append(.passThrough)
                } else {
                    state = .suppressedAfterMove(button: activeButton)
                    outputs.append(.consume)
                }
                return outputs
            }
            return [.consume]

        case .dragging(let activeButton, let origin, let lastPoint, let mode, let direction, let context, let downApp):
            if let button, button != activeButton { return [.passThrough] }
            if let appContext, appContext != downApp {
                return reset() + [.passThrough]
            }
            var nextDirection: GestureDirection?
            let outputs: [GestureEngineOutput]
            switch mode {
            case "spaces":
                let dx = point.x - origin.x
                let action = config.binding(for: activeButton).action(for: dx < 0 ? .left : .right)
                lastSpaceDisplacement = desktopDisplacement(dx, action: action) ?? 0
                outputs = [.spaceSwipe(phase: .changed, displacement: lastSpaceDisplacement), .consume]
            case "pan":
                outputs = [.panDelta(dx: point.x - lastPoint.x, dy: point.y - lastPoint.y), .consume]
            default:
                // Once a horizontal command is armed, crossing the origin must
                // never substitute the other direction's action.
                nextDirection = config.binding(for: activeButton).drag == "spaces"
                    ? direction : dominantDirection(from: origin, to: point)
                outputs = [.consume]
            }
            state = .dragging(button: activeButton, origin: origin, lastPoint: point,
                              mode: mode, direction: nextDirection, context: context, appContext: downApp)
            return outputs

        case .holdingPanel(let activeButton, let origin, let panelCenter, let prevSlot, let context, let downApp):
            if let button, button != activeButton { return [.passThrough] }
            if let appContext, appContext != downApp {
                return reset() + [.passThrough]
            }
            let slot = panelActionIndex(origin: origin, center: panelCenter, at: point)
            if slot != prevSlot {
                state = .holdingPanel(
                    button: activeButton,
                    origin: origin,
                    panelCenter: panelCenter,
                    highlightedSlot: slot,
                    context: context,
                    appContext: downApp
                )
                return [.updateRadialPanelHighlight(slotIndex: slot), .consume]
            }
            return [.consume]
        }
    }

    public func handleHoldTimerFired(
        token: UInt64,
        config: MacMouseConfiguration,
        visibleBounds: Rect2D? = nil,
        trackpadSecondary: Bool = false
    ) -> [GestureEngineOutput] {
        guard case .pressed(let button, let origin, _, let activeToken, let context, let downApp) = state,
              activeToken == token else {
            return []
        }
        let binding = config.binding(for: button)
        if button == .right && binding.hold == "region" {
            captureRecordingIntent = nil
            if trackpadSecondary {
                // Two-finger movement can scroll instead of dragging. Offer a
                // visible handoff to a normal one-finger drag on release.
                state = .selectingRegion(origin: origin, app: downApp, trackpad: true)
                return [.beginCapture(origin)]
            }
            state = .regionArmed(origin: origin, app: downApp)
            return []
        } else if binding.hold == "panel" {
            let layout = holdLayout(config, context: context)
            guard !layout.isEmpty else {
                state = assignedHoldUp == nil ? .holdFired(button: button)
                    : .middleHeld(origin: origin, moved: false, context: context, appContext: downApp)
                return []
            }
            activePanelLayout = layout
            let clampedCenter = RadialWheelMath.clampedPanelCenter(
                origin: origin,
                panelDiameter: RadialWheelMath.defaultPanelDiameter,
                visibleBounds: visibleBounds,
                layout: layout
            )
            state = .holdingPanel(
                button: button,
                origin: origin,
                panelCenter: clampedCenter,
                highlightedSlot: nil,
                context: context,
                appContext: downApp
            )
            return [.openRadialPanel(center: clampedCenter, context: context)]
        } else if assignedHoldUp != nil {
            state = .middleHeld(origin: origin, moved: false, context: context, appContext: downApp)
        } else if binding.hold != "none" && binding.hold != "native" {
            state = .holdFired(button: button)
            return [.executeAction(actionID: binding.hold, context: context)]
        }
        return []
    }

    public func handleMouseUp(
        button: MouseButtonID,
        at point: Point2D,
        config: MacMouseConfiguration,
        appContext: AppExecutionContext? = nil,
        hasSnappedWindow: Bool = false,
        nowMs: Double? = nil
    ) -> [GestureEngineOutput] {
        lastReleaseWasHoldUp = false
        if pendingCaptureReleases.remove(button) != nil {
            if let app = captureApp, let appContext, app != appContext { return cancelCapture() + [.consume] }
            return [.consume]
        }
        switch state {
        case .idle:
            return [.passThrough]

        case .passingThroughNativeDrag(let activeButton):
            guard button == activeButton else { return [.passThrough] }
            state = .idle
            return [.passThrough]

        case .suppressedAfterMove(let activeButton), .holdFired(let activeButton):
            guard button == activeButton else { return [.passThrough] }
            state = .idle
            return [.consume]

        case .middleHeld(let origin, let moved, let context, let downApp):
            guard button == .middle else { return [.passThrough] }
            state = .idle
            defer { assignedHoldUp = nil }
            let binding = config.binding(for: .middle)
            guard appContext == nil || appContext == downApp, config.gestureContext(for: downApp) == context,
                  binding.holdUp == assignedHoldUp else { return [.consume] }
            if isUpwardRelease(from: origin, to: point, config: config) {
                lastReleaseWasHoldUp = true
                return [.executeAction(actionID: binding.holdUp, context: context), .consume]
            }
            // Returning after a drag cancels both actions, including the stationary hold.
            guard !moved, origin.distance(to: point) < holdDragThreshold,
                  !["none", "native", "panel"].contains(binding.hold) else { return [.consume] }
            return [.executeAction(actionID: binding.hold, context: context), .consume]

        case .regionArmed(_, let app):
            guard button == .right else { return [.passThrough] }
            state = .idle
            defer { captureRecordingIntent = nil }
            guard captureRecordingIntent == nil, appContext == nil || appContext == app else { return [.consume] }
            return [.replayNativeClick(button: .right, location: point), .consume]

        case .selectingRegion(let start, let app, let trackpad):
            guard button == .right else { return [.passThrough] }
            state = .idle
            captureRecordingIntent = nil
            guard appContext == nil || appContext == app else { return [.cancelCapture, .consume] }
            let hasArea = abs(start.x - point.x) >= 2 && abs(start.y - point.y) >= 2
            if !hasSnappedWindow && (!hasArea || (trackpad && start.distance(to: point) < Double(config.preferences.rightDragThreshold))) {
                return trackpad ? [.continueCaptureWithPrimary, .consume] : [.cancelCapture, .consume]
            }
            return [.finishCapture(point), .consume]

        case .pressed(let activeButton, let origin, let downMs, let timerToken, let context, let downApp):
            guard button == activeButton else { return [.passThrough] }
            // On a quick flick the OS can coalesce all intermediate moves.
            let binding = config.binding(for: activeButton)
            let dragDistance = binding.drag == "spaces" ? 6 : Double(max(4, config.preferences.dragThresholdPx))
            if (appContext == nil || downApp == appContext),
               ["spaces", "dirs", "pan"].contains(binding.drag), origin.distance(to: point) >= dragDistance {
                let moves = handleMouseMovedOrDragged(button: button, at: point, config: config, appContext: appContext)
                if case .pressed = state {
                    state = .idle
                    return moves
                }
                return moves.filter { $0 != .consume } + handleMouseUp(button: button, at: point, config: config, appContext: appContext, nowMs: nowMs)
            }
            state = .idle
            var outputs: [GestureEngineOutput] = []
            if let timerToken {
                outputs.append(.cancelHoldTimer(token: timerToken))
            }
            if let appContext, appContext != downApp {
                return outputs + [.consume]
            }
            if movedBeforeHold || (binding.drag == "none" && origin.distance(to: point) > 12) {
                return outputs + [.consume]
            }
            // Unassigned middle holds have no timer. A long stationary press
            // must still not fall through to an unrelated click action.
            if button == .middle, binding.hold == "none", let nowMs,
               nowMs - downMs >= Double(config.preferences.holdDelayMs) {
                return outputs + [.consume]
            }
            if binding.click == "native" {
                outputs.append(.replayNativeClick(button: activeButton, location: point))
            } else if binding.click != "none" {
                outputs.append(.executeAction(actionID: binding.click, context: context))
            }
            outputs.append(.consume)
            return outputs

        case .dragging(let activeButton, let origin, _, let mode, let direction, let context, let downApp):
            guard button == activeButton else { return [.passThrough] }
            if let appContext, appContext != downApp {
                return reset() + [.consume]
            }
            state = .idle
            let binding = config.binding(for: activeButton)
            if mode == "spaces" {
                let dx = point.x - origin.x
                let action = binding.action(for: dx < 0 ? .left : .right)
                let displacement = desktopDisplacement(dx, action: action) ?? 0
                return [.spaceSwipe(phase: .ended, displacement: displacement), .consume]
            } else if mode == "dirs" {
                if binding.drag == "spaces" {
                    let dx = point.x - origin.x
                    guard abs(dx) >= Double(max(6, config.preferences.dragThresholdPx)),
                          abs(dx) > abs(point.y - origin.y) * 1.25,
                          direction == (dx < 0 ? .left : .right) else { return [.consume] }
                }
                let resolvedDir = direction ?? dominantDirection(from: origin, to: point)
                let actionID = binding.action(for: resolvedDir)
                if actionID != "none" && actionID != "native" {
                    return [.executeAction(actionID: actionID, context: context), .consume]
                }
            } else if mode != "pan" && mode != "none" && mode != "native" {
                return [.executeAction(actionID: mode, context: context), .consume]
            }
            return [.consume]

        case .holdingPanel(let activeButton, let origin, let panelCenter, _, let context, let downApp):
            guard button == activeButton else { return [.passThrough] }
            defer { activePanelLayout = nil; assignedHoldUp = nil }
            state = .idle
            var outputs: [GestureEngineOutput] = [.closeRadialPanel]
            guard appContext == nil || appContext == downApp, let layout = activePanelLayout,
                  config.gestureContext(for: downApp) == context,
                  layout == holdLayout(config, context: context) else {
                return outputs + [.consume]
            }
            // Strictly compute slot from release point relative to clamped panelCenter (NEVER fall back to stale highlight!).
            // Center deadzone or out-of-range release MUST cancel cleanly.
            if let slotIndex = panelActionIndex(origin: origin, center: panelCenter, at: point) {
                let slots = layout.slots + layout.tools
                if slots.indices.contains(slotIndex) {
                    let actionID = slots[slotIndex]
                    if actionID != "none" && actionID != "native" {
                        lastReleaseWasHoldUp = slotIndex == 0 && actionID == assignedHoldUp
                        outputs.append(.executeAction(actionID: actionID, context: context))
                    }
                }
            } else if !layout.hasWheel, let assignedHoldUp, config.binding(for: .middle).holdUp == assignedHoldUp,
                      isUpwardRelease(from: origin, to: point, config: config) {
                // With a toolbar alone there is no top sector. An actual toolbar hit still wins.
                lastReleaseWasHoldUp = true
                outputs.append(.executeAction(actionID: assignedHoldUp, context: context))
            }
            outputs.append(.consume)
            return outputs
        }
    }

    /// Swallow the pending right-button release after cancellation, even before the selection UI appears.
    public func cancelCapture() -> [GestureEngineOutput] {
        captureRecordingIntent = nil
        switch state {
        case .regionArmed:
            state = .suppressedAfterMove(button: .right)
            return []
        case .selectingRegion:
            state = .suppressedAfterMove(button: .right)
            return [.cancelCapture]
        default:
            return []
        }
    }

    /// Safely aborts any in-flight gesture when the event tap or application changes.
    public func reset() -> [GestureEngineOutput] {
        let current = state
        if captureApp != nil { pendingCaptureReleases.insert(.right) }
        if case .suppressedAfterMove(.right) = current { pendingCaptureReleases.insert(.right) }
        captureRecordingIntent = nil
        state = .idle
        movedBeforeHold = false
        activePanelLayout = nil
        assignedHoldUp = nil
        lastReleaseWasHoldUp = false
        switch current {
        case .selectingRegion: return [.cancelCapture]
        case .dragging(_, _, _, "spaces", _, _, _):
            return [.spaceSwipe(phase: .cancelled, displacement: lastSpaceDisplacement)]
        case .idle, .dragging, .holdFired, .middleHeld, .regionArmed, .passingThroughNativeDrag, .suppressedAfterMove:
            return []
        case .pressed(_, _, _, let token, _, _):
            if let token { return [.cancelHoldTimer(token: token)] }
            return []
        case .holdingPanel:
            return [.closeRadialPanel]
        }
    }

    private func holdLayout(_ config: MacMouseConfiguration, context: PanelContext) -> PanelLayout {
        assignedHoldUp == nil ? config.panelLayout(for: context) : config.middleHoldLayout(for: context)
    }

    private func isUpwardRelease(from origin: Point2D, to point: Point2D, config: MacMouseConfiguration) -> Bool {
        let up = origin.y - point.y
        return up >= Double(max(6, config.preferences.dragThresholdPx)) && up > abs(point.x - origin.x) * 1.25
    }

    // The sign sent to the desktop driver represents the assigned destination.
    // Returning through a side assigned to a discrete command cancels the swipe.
    private func desktopDisplacement(_ dx: Double, action: String) -> Double? {
        switch action {
        case "prev": return -abs(dx)
        case "next": return abs(dx)
        default: return nil
        }
    }

    private func panelActionIndex(origin: Point2D, center: Point2D, at point: Point2D) -> Int? {
        // Clamping near a screen edge can place the stationary pointer directly over an action.
        guard let layout = activePanelLayout, origin.distance(to: point) >= holdDragThreshold else { return nil }
        return RadialWheelMath.actionIndex(from: center, to: point, layout: layout)
    }

    private func dominantDirection(from origin: Point2D, to point: Point2D) -> GestureDirection {
        let dx = point.x - origin.x
        let dy = point.y - origin.y
        if abs(dx) >= abs(dy) {
            return dx >= 0 ? .right : .left
        } else {
            return dy >= 0 ? .down : .up
        }
    }
}

public struct ResolvedAppRule: Equatable, Sendable {
    public let profile: PanelContext
    public let gestureEnabled: Bool
    public let scrollEnabled: Bool
    public let doubleRightClickToCollect: Bool
    public let rightHoldCaptureEnabled: Bool
}

extension MacMouseConfiguration {
    public func gestureContext(for appContext: AppExecutionContext) -> PanelContext? {
        let rule = resolvedRule(for: appContext)
        return rule.gestureEnabled ? rule.profile : nil
    }

    public func resolvedRule(for app: AppExecutionContext) -> ResolvedAppRule {
        let rule = resolveRule(bundleIdentifier: app.bundleIdentifier, appName: app.appName)
        return resolvedRule(for: app, override: rule)
    }

    /// Settings previews and live mouse/trackpad dispatch must agree even before saving a draft.
    public func resolvedRule(for app: AppExecutionContext, override rule: AppRule?) -> ResolvedAppRule {
        let automatic = PanelContext.automatic(app.bundleIdentifier)
        let gestures = preferences.enabled && rule?.gestureEnabled != false
        return ResolvedAppRule(
            profile: usesAppPanels ? rule?.profile ?? automatic : automatic,
            gestureEnabled: gestures,
            scrollEnabled: preferences.enabled && rule?.scrollEnabled != false,
            doubleRightClickToCollect: gestures && preferences.fileBasketEnabled && !preferences.collectionSources.isEmpty
                && (rule?.doubleRightClickToCollect ?? preferences.doubleRightClickToCollect),
            rightHoldCaptureEnabled: gestures && (rule?.rightHoldCaptureEnabled ?? preferences.rightHoldCaptureEnabled)
        )
    }
}
