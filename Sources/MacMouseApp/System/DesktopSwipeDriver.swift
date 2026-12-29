import AppKit
import CoreGraphics
import IOKit
import MacMouseCore

/// Interactive Spaces transitions use Dock's undocumented gesture protocol.
/// Resolve optional symbols at runtime. No gesture is posted by the availability check.
/// Layout references: Mac Mouse Fix (TouchSimulator) and joshuarli/iss (IOHID data).
@MainActor
enum DesktopSwipeEvent {
    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        guard let pointer = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(pointer, to: type)
    }

    private typealias Create = @convention(c) (CFAllocator?, UInt32, UInt64, UInt32) -> Unmanaged<CFTypeRef>?
    private typealias Integer = @convention(c) (CFTypeRef, UInt32, Int) -> Void
    private typealias Real = @convention(c) (CFTypeRef, UInt32, Double) -> Void
    private typealias Append = @convention(c) (CFTypeRef, CFTypeRef, UInt32) -> Void
    private typealias Attach = @convention(c) (CGEvent, CFTypeRef) -> Void
    private typealias CopyHID = @convention(c) (CGEvent) -> Unmanaged<CFTypeRef>?
    private typealias GetValue = @convention(c) (CFTypeRef, UInt32) -> Double
    private typealias GetPhase = @convention(c) (CFTypeRef) -> UInt32
    private static let create = symbol("IOHIDEventCreate", Create.self)
    private static let setInteger = symbol("IOHIDEventSetIntegerValue", Integer.self)
    private static let setReal = symbol("IOHIDEventSetDoubleValue", Real.self)
    private static let append = symbol("IOHIDEventAppendEvent", Append.self)
    private static let attach = symbol("SLEventSetIOHIDEvent", Attach.self)
    private static let copyHID = symbol("SLEventCopyIOHIDEvent", CopyHID.self)
    private static let readValue = symbol("IOHIDEventGetDoubleValue", GetValue.self)
    private static let readPhase = symbol("IOHIDEventGetPhase", GetPhase.self)

    private static let swipe: UInt32 = 23
    private static let velocity: UInt32 = 9
    private static let motionField = (swipe << 16) + 1
    private static let progressField = (swipe << 16) + 2
    private static let flavorField = (swipe << 16) + 5

    static let available: Bool = {
        for phase in [DesktopSwipePhase.began, .changed, .ended, .cancelled] {
            guard let samples = make(phase, position: -0.25, speed: -1), let event = samples.first else { return false }
            if #available(macOS 27, *) {
                guard let decoded = copyHID?(event)?.takeRetainedValue(), let readValue, let readPhase,
                      readPhase(decoded) == phase.rawValue,
                      abs(readValue(decoded, progressField) + 0.25) < 0.0001 else { return false }
            } else if samples.count != 2 { return false }
        }
        return true
    }()

    static func make(_ phase: DesktopSwipePhase, position: Double, speed: Double) -> [CGEvent]? {
        guard let event = CGEvent(source: nil), let dockControl = CGEventType(rawValue: 30) else { return nil }
        event.type = dockControl
        let terminal = phase == .ended || phase == .cancelled
        if #available(macOS 27, *) {
            guard let create, let setInteger, let setReal, let append, let attach else { return nil }
            let stamp = mach_absolute_time()
            guard let parent = create(nil, swipe, stamp, phase.rawValue << 24)?.takeRetainedValue() else { return nil }
            setInteger(parent, motionField, 1) // Horizontal
            setInteger(parent, flavorField, 3) // Primary Dock gesture
            setReal(parent, progressField, position)
            if terminal {
                guard let child = create(nil, velocity, stamp, 0)?.takeRetainedValue() else { return nil }
                let base = velocity << 16
                setReal(child, base, speed)
                setReal(child, base + 1, speed)
                append(parent, child, 0)
            }
            attach(event, parent)
            return [event]
        }
        // Earlier systems carry the same gesture on CGEvent fields and require
        // a companion gesture marker. Unsupported fields abort the gesture.
        guard let marker = CGEvent(source: nil), let gesture = CGEventType(rawValue: 29) else { return nil }
        marker.type = gesture
        let unit = Double(Float(bitPattern: 1))
        let fields: [(UInt32, Double)] = [
            (110, Double(swipe)), (123, 1), (165, 1), (124, position),
            (132, Double(phase.rawValue)), (134, Double(phase.rawValue)),
            (119, unit), (139, unit), (129, speed), (130, speed)
        ]
        for (index, value) in fields {
            guard let field = CGEventField(rawValue: index) else { return nil }
            event.setDoubleValueField(field, value: value)
        }
        guard let encoded = CGEventField(rawValue: 135) else { return nil }
        event.setIntegerValueField(encoded, value: Int64(Float(position).bitPattern))
        return [event, marker]
    }

    /// A discrete mouse binding uses the same gesture as the interactive drag.
    static func switchOneSpace(next: Bool) -> Bool {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let offset = (next ? -1.0 : 1.0) * progressForOneSpace(on: screen)
        guard available, let begin = make(.began, position: 0, speed: 0),
              let move = make(.changed, position: offset, speed: 0),
              let end = make(.ended, position: offset, speed: 0) else { return false }
        for event in begin + move + end { event.post(tap: .cgSessionEventTap) }
        return true
    }

    /// Dock normalizes an offset across the pointer display's entire set of Spaces.
    static func progressForOneSpace(on screen: NSScreen?) -> Double {
        typealias Connection = @convention(c) () -> Int32
        typealias Displays = @convention(c) (Int32) -> Unmanaged<CFArray>?
        guard let connection = symbol("CGSMainConnectionID", Connection.self),
              let displays = symbol("CGSCopyManagedDisplaySpaces", Displays.self),
              let list = displays(connection())?.takeRetainedValue() as? [[String: Any]],
              let screen,
              let number = screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return 2 }
        let id = CFUUIDCreateString(nil, uuid) as String
        let item = list.first { ($0["Display Identifier"] as? String)?.caseInsensitiveCompare(id) == .orderedSame }
        let count = max(2, (item?["Spaces"] as? [Any])?.count ?? 2)
        return Double(count) / Double(count - 1)
    }
}

@MainActor
final class DesktopSwipeDriver {
    private var motion = DesktopSwipeMotion()
    private var scale = 1.0
    private var active = false
    private var lastPosition = 0.0
    private var pending: DispatchSourceTimer?
    private var lastPost = 0.0
    private var startScreen: NSScreen?
    private var speedPercent = 100
    private static let spaceGap: Double = 63
    private let interval = 1.0 / 120.0
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    func prepare(speedPercent: Int) {
        let pointer = NSEvent.mouseLocation
        startScreen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        self.speedPercent = speedPercent
    }

    /// Only used when a local event cannot be constructed, never after a
    /// gesture has started. A desktop boundary is not an error.
    func handle(_ phase: DesktopSwipePhase, displacement: Double) -> String? {
        if phase == .began {
            cancel()
            let width = startScreen?.frame.width ?? 1440
            motion = DesktopSwipeMotion(pageWidth: width + Self.spaceGap, speedPercent: speedPercent)
            scale = DesktopSwipeEvent.progressForOneSpace(on: startScreen)
        }
        let progress = motion.update(displacement: displacement, time: now) * scale
        switch phase {
        case .began:
            active = DesktopSwipeEvent.available && send(.began, progress)
        case .changed:
            if active { scheduleChange() }
        case .ended:
            stopPending()
            if !active { return motion.shouldSwitch ? (progress < 0 ? "next" : "prev") : nil }
            if progress != lastPosition { _ = send(.changed, progress) }
            if motion.shouldSwitch {
                if !send(.ended, progress, speed: motion.releaseVelocity * scale) { cancel() }
                active = false
            } else {
                cancel()
            }
        case .cancelled:
            cancel()
        }
        return nil
    }

    func cancel() {
        stopPending()
        if active { _ = send(.cancelled, lastPosition) }
        active = false
    }

    private func scheduleChange() {
        // A high polling rate mouse can generate many samples per display frame.
        // Keep the newest accumulated position, including the last one before a pause.
        if pending != nil { return }
        let delay = interval - (now - lastPost)
        if delay <= 0 { flush(); return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.flush() }
        }
        timer.schedule(deadline: .now() + delay, leeway: .microseconds(300))
        pending = timer
        timer.resume()
    }

    private func stopPending() {
        pending?.cancel()
        pending = nil
    }

    private func flush() {
        stopPending()
        let progress = motion.progress * scale
        if active, progress != lastPosition { _ = send(.changed, progress) }
    }

    private func send(_ phase: DesktopSwipePhase, _ position: Double, speed: Double = 0) -> Bool {
        guard let events = DesktopSwipeEvent.make(phase, position: position, speed: speed) else { return false }
        for event in events { event.post(tap: .cgSessionEventTap) }
        lastPost = now
        lastPosition = position
        return true
    }
}
