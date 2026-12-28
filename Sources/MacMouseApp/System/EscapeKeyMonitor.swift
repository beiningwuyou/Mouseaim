import AppKit
@preconcurrency import CoreGraphics

@MainActor
final class EscapeKeyMonitor {
    private var tap: CFMachPort?
    private var local: Any?
    private var cancel: (() -> Void)?
    private var releaseTimeout: Timer?
    private let releaseLimit: TimeInterval = 2

    func start(globally: Bool = true, cancel: @escaping () -> Void) {
        self.cancel = cancel
        guard tap == nil, local == nil else { return }
        if globally, EventTapController.access() == .global, installTap() { return }
        listenLocally()
    }

    func stop() {
        cancel = nil
        if releaseTimeout == nil { detach() }
    }

    func consumes(_ event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.keyboardEventKeycode) == 53 else { return false }
        if event.type == .keyUp {
            guard releaseTimeout != nil else { return false }
            released()
            return true
        }
        guard event.type == .keyDown else { return false }
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            releaseTimeout?.fireDate = Date(timeIntervalSinceNow: releaseLimit)
            return releaseTimeout != nil
        }
        if releaseTimeout != nil { released() }
        guard let cancel else { return false }
        self.cancel = nil
        // A lost key-up must not leave a tap installed.
        let timeout = Timer(timeInterval: releaseLimit, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.released() }
        }
        releaseTimeout = timeout
        RunLoop.main.add(timeout, forMode: .common)
        cancel()
        return true
    }

    private func released() {
        releaseTimeout?.invalidate()
        releaseTimeout = nil
        if cancel == nil { detach() }
    }

    private func listenLocally() {
        local = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let cg = event.cgEvent, self?.consumes(cg) == true else { return event }
            return nil
        }
    }

    private func installTap() -> Bool {
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<EscapeKeyMonitor>.fromOpaque(info).takeUnretainedValue()
            let box = UncheckedCGEventBox(event: event)
            let consume = MainActor.assumeIsolated {
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    owner.detach()
                    if owner.cancel != nil { owner.listenLocally() }
                    return false
                }
                return owner.consumes(box.event)
            }
            return consume ? nil : Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: NSEvent.EventTypeMask([.keyDown, .keyUp]).rawValue,
            callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func detach() {
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        if let local { NSEvent.removeMonitor(local) }
        local = nil
    }

    isolated deinit {
        releaseTimeout?.invalidate()
        detach()
    }
}
