import AppKit
import MacMouseCore

/// Only physical presses can arm the panel. A stationary trio is also how
/// macOS starts accessibility dragging, so finger count alone is insufficient.
struct TrackpadPanelPress {
    struct Finger: Equatable {
        let id: Int
        let device: Int
        let point: CGPoint
    }

    enum Phase: Equatable { case idle, waiting, timing, panel, restoring, draining }
    enum Decision: Equatable { case pass, deferDown, startHold, suppress, restoreDown, move, release, cancel }

    private(set) var phase: Phase = .idle
    private var initial: [Finger] = []
    private var blocked = false
    private var lastFrame = -Double.infinity
    private var pressureBegan = -Double.infinity
    private(set) var secondaryContact = TwoFingerContact()
    private var origin = CGPoint.zero
    var canPress: Bool { !blocked && initial.count == 3 && phase == .idle }

    mutating func beginPrimarySequence() {
        // A lost release after a focus change must not eat the next ordinary click.
        if phase == .draining { phase = .idle }
    }

    mutating func pointerMoved(to point: CGPoint) {
        if (phase == .waiting || phase == .timing) && hypot(point.x - origin.x, point.y - origin.y) >= 5 {
            invalidate()
        }
    }

    // Only the three contacts at the start of this sequence can qualify.
    // Stored points are in trackpad points (72/inch), never screen coordinates.
    mutating func contacts(_ fingers: [Finger], cancelled: Bool, now: Double) -> Decision {
        guard fingers.count == 3, !cancelled, phase != .panel, !blocked else {
            return contactCount(fingers.count, cancelled: cancelled, now: now)
        }
        lastFrame = now
        if initial.isEmpty { initial = fingers }
        for finger in fingers {
            guard let start = initial.first(where: { $0.id == finger.id }),
                  start.device == finger.device, finger.device == initial[0].device,
                  hypot(start.point.x - finger.point.x, start.point.y - finger.point.y) <= 6 else {
                invalidate()
                break
            }
        }
        return .pass
    }

    private mutating func contactCount(_ count: Int, cancelled: Bool, now: Double) -> Decision {
        lastFrame = now
        if phase == .panel {
            if cancelled || count > 3 {
                reset()
                return .cancel
            }
            // Once open, lifting two fingers to steer with one is allowed.
            if count == 0 { return finishBeforeMouseUp() }
        } else if count == 0 || cancelled {
            invalidate()
            blocked = cancelled && count != 0
        } else if count > 3 || !initial.isEmpty {
            invalidate()
        }
        return .pass
    }

    mutating func pressure(stage: Int, now: Double) -> Decision {
        secondaryContact.pressure(stage: stage, now: now)
        if stage == 0 {
            if phase == .panel { return finishBeforeMouseUp() }
            if phase == .timing { invalidate() }
            pressureBegan = -.infinity
        } else if stage == 1, !initial.isEmpty, !blocked {
            pressureBegan = now
            if phase == .waiting {
                phase = .timing
                return .startHold
            }
        }
        return .pass
    }

    mutating func down(at point: CGPoint, now: Double, physicalButton: Bool) -> Decision {
        beginPrimarySequence()
        // Accessibility drag can produce a synthetic down just before the real one.
        if phase == .waiting && physicalButton {
            phase = .timing
            return .startHold
        }
        guard phase == .idle else { return .suppress }
        guard !blocked, initial.count == 3, now - lastFrame < 0.75 else { return .pass }
        origin = point
        if physicalButton || now - pressureBegan < 0.10 {
            phase = .timing
            return .startHold
        }
        // A pressure event can arrive immediately AFTER the button. Keep the
        // exact original down for the first native drag or a short release.
        phase = .waiting
        return .deferDown
    }

    mutating func drag(to point: CGPoint) -> Decision {
        switch phase {
        case .idle: return .pass
        case .panel: return .move
        case .draining: return .suppress
        case .timing where hypot(point.x - origin.x, point.y - origin.y) < 5:
            return .suppress
        case .timing, .waiting, .restoring:
            invalidate()
            phase = .idle
            return .restoreDown
        }
    }

    mutating func up() -> Decision {
        let before = phase
        phase = .idle
        pressureBegan = -.infinity
        switch before {
        case .idle: return .pass
        case .waiting, .timing, .restoring: return .restoreDown
        case .panel: return .release
        case .draining: return .suppress
        }
    }

    mutating func open() -> Bool {
        guard phase == .timing, !blocked, initial.count == 3 else { return false }
        phase = .panel
        return true
    }

    mutating func invalidate() {
        initial.removeAll(keepingCapacity: true)
        pressureBegan = -.infinity
        blocked = true
        if phase == .timing || phase == .waiting { phase = .restoring }
    }

    mutating func reset() {
        let suppressTail = phase != .idle
        self = Self()
        if suppressTail { phase = .draining }
    }

    private mutating func finishBeforeMouseUp() -> Decision {
        reset()
        return .release
    }
}

extension TrackpadPanelPress {
    /// Quartz may deliver AppKit pressure inside a gesture envelope. Decode
    /// the inner type before asking for type-specific properties.
    mutating func observe(_ event: NSEvent, now: Double) -> Decision {
        switch event.type {
        case .pressure:
            return pressure(stage: event.stage, now: now)
        case .gesture:
            let touches = event.allTouches()
            guard !touches.isEmpty else { return .pass } // Empty envelopes are not lifts.
            let indirect = touches.filter { $0.type == .indirect }
            guard !indirect.isEmpty else { return .pass }
            let cancelled = indirect.contains { $0.phase == .cancelled }
            let active = indirect.filter { NSTouch.Phase.touching.contains($0.phase) }
            let device = active.first?.device as? NSObject
            let pair = active.count == 2 && !cancelled && active.allSatisfy { device?.isEqual($0.device) == true }
            secondaryContact.update(isPair: pair)
            // Only read coordinates for an actual candidate. Other indirect devices
            // (including remote pointers) need not have usable pad geometry.
            if active.count != 3 || cancelled || phase == .panel || blocked {
                return contactCount(active.count, cancelled: cancelled, now: now)
            }
            var fingers: [Finger] = []
            for touch in active {
                let size = touch.deviceSize
                guard size.width > 0, size.height > 0 else { invalidate(); return .pass }
                let position = touch.normalizedPosition
                fingers.append(Finger(id: touch.identity.hash, device: (touch.device as? NSObject)?.hash ?? 0,
                                      point: CGPoint(x: position.x * size.width, y: position.y * size.height)))
            }
            return contacts(fingers, cancelled: false, now: now)
        default: return .pass
        }
    }

    static func isPhysicalButton(_ event: CGEvent) -> Bool {
        // Synthesized tap-to-click and accessibility drag can both report a
        // pressure of 1 and advertise .pressure. A touch-subtype down still
        // needs an actual stage-1 event. Exclude ordinary mouse buttons.
        guard event.getIntegerValueField(.mouseEventSubtype) == 0,
              let mouse = NSEvent(cgEvent: event), mouse.type == .leftMouseDown else { return false }
        return mouse.associatedEventsMask.contains(.pressure)
    }
}

extension MacMouseConfiguration {
    func canOpenTrackpadPanel(in app: AppExecutionContext) -> Bool {
        guard let context = gestureContext(for: app) else { return false }
        return !panelLayout(for: context).isEmpty
    }

    /// Never inherit a middle click, desktop swipe or alternate hold action.
    var forTrackpadPanel: Self {
        var result = self
        result.keys[.middle] = KeyBinding(click: "none", hold: "panel", drag: "none", left: "none", right: "none")
        return result
    }
}

/// Some physical clicks arrive as ordinary mouse events. A two-finger
/// scroll or resting hand alone must never reclassify a mouse press.
struct TwoFingerContact {
    private var pair = false
    private var pressedAt: TimeInterval?

    mutating func update(isPair: Bool) {
        pair = isPair
        if !pair { pressedAt = nil }
    }

    mutating func pressure(stage: Int, now: TimeInterval) {
        if stage == 0 { pressedAt = nil }
        if stage == 1, pair, pressedAt == nil { pressedAt = now }
    }

    func recentlyPressed(at now: TimeInterval) -> Bool {
        guard let pressedAt else { return false }
        return (0...0.10).contains(now - pressedAt)
    }
}

enum SecondaryClickSource { case native, mouse, trackpad }

struct InputListeners: Equatable {
    enum SecondaryMode { case disabled, trackpadOnly, mixed }
    var mouse = false
    var trackpad = false
    var secondary: SecondaryMode = .disabled

    var handlesSecondaryClick: Bool { secondary != .disabled }
    var needsSession: Bool { mouse || handlesSecondaryClick || trackpad }
    var needsGestureTap: Bool { trackpad || secondary == .mixed }

    /// Resolve once, on down. Drag/up often carry no contact or pressure metadata.
    func secondarySource(touch: Bool, supportsPressure: Bool, recentPair: Bool) -> SecondaryClickSource {
        switch secondary {
        case .disabled: return .native
        case .trackpadOnly: return .trackpad
        case .mixed:
            if touch || supportsPressure { return .trackpad }
            // An unrelated pressure frame must not let a blocked mouse bypass its scope.
            guard mouse else { return .native }
            return recentPair ? .trackpad : .mouse
        }
    }

    func secondarySource(for down: CGEvent, recentPair: Bool) -> SecondaryClickSource {
        guard down.type == .rightMouseDown else { return .native }
        let subtype = down.getIntegerValueField(.mouseEventSubtype)
        let touch = subtype == Int64(NSEvent.EventSubtype.touch.rawValue)
        let pressure = secondary == .mixed && !touch &&
            NSEvent(cgEvent: down)?.associatedEventsMask.contains(.pressure) == true
        return secondarySource(touch: touch, supportsPressure: pressure, recentPair: recentPair)
    }

    func eventMask(for config: MacMouseConfiguration) -> CGEventMask {
        var mask: NSEvent.EventTypeMask = []
        if mouse {
            mask.formUnion([.otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel, .mouseMoved])
            if !config.binding(for: .left).isPureNative || config.monitorsBasketDrags || config.monitorsBasketClicks {
                mask.formUnion([.leftMouseDown, .leftMouseUp, .leftMouseDragged])
            }
        }
        if trackpad {
            mask.formUnion([.leftMouseDown, .leftMouseUp, .leftMouseDragged, .mouseMoved,
                            .rightMouseDown, .otherMouseDown, .scrollWheel])
        }
        if handlesSecondaryClick && (!config.binding(for: .right).isPureNative || config.monitorsBasketClicks) {
            mask.formUnion([.rightMouseDown, .rightMouseDragged, .rightMouseUp, .mouseMoved])
            if config.monitorsBasketClicks {
                // These events can interrupt a pending double click, even without a mouse.
                mask.formUnion([.leftMouseDown, .otherMouseDown, .scrollWheel])
            }
        }
        return mask.rawValue
    }

    /// Called after the three-finger panel and pending click cancellation.
    func routesToMouseEngine(_ type: CGEventType) -> Bool {
        switch type {
        case .rightMouseDown, .rightMouseDragged, .rightMouseUp, .mouseMoved:
            return handlesSecondaryClick
        default:
            return mouse
        }
    }

    enum Recovery { case none, session, gesture }

    func recovery(sessionIsLive: Bool, trackpadIsLive: Bool) -> Recovery {
        if !sessionIsLive && needsSession { return .session }
        if needsGestureTap && !trackpadIsLive { return .gesture }
        return .none
    }

    static func requested(allowTap: Bool, access: MouseAccess, preferences: MacMousePreferences,
                          devices: DeviceTapGateDecision, hasExternalMouse: Bool) -> Self {
        guard allowTap, preferences.enabled, access == .global else { return Self() }
        return Self(mouse: devices.allowsTap, trackpad: preferences.trackpadPanelEnabled,
                    secondary: hasExternalMouse ? .mixed : .trackpadOnly)
    }
}
