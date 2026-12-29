import AppKit
@preconcurrency import ApplicationServices
@preconcurrency import CoreGraphics
import Foundation
import MacMouseCore

struct UncheckedCGEventBox: @unchecked Sendable {
    let event: CGEvent
}

/// Manages the global CGEventTap safely:
/// - Never prompts TCC at startup (uses AXIsProcessTrusted() passively)
/// - Mouse mappings require an eligible mouse. A trackpad alone can use secondary clicks and the panel.
/// - Clears pending gestures & smooth scroll momentum on disable, disconnect, or frontmost app switch
/// - Taps only minimal required mouse events (left/right untouched when native)
/// - Ignores synthetic events via syntheticEventTag (prevents recursion)
/// - Passes continuous trackpad scroll untouched
/// - Uses edge-clamped screen center coordinates consistently between overlay & gesture engine
@MainActor
public final class EventTapController {
    public private(set) var status: EventTapStatus = .inactive(reason: "未启动")
    public var onStatusChanged: ((EventTapStatus) -> Void)?
    // Installed only while the input diagnostic window is open. No keyboard events.
    var onInputSignal: ((CGEventType, CGEvent) -> Void)?
    var onRecognizedInput: ((String, String) -> Void)?
    var passToPractice: ((CGEventType, CGEvent) -> Bool)?
    var onFinderActionRequested: ((String, QuickActionOrigin?) -> Void)?
    var onPanelOpened: (() -> Void)?
    var onBasketDrag: (() -> Void)?
    var onBasketCollect: ((BasketRightClick.Target) -> Void)?
    var pinsAtPoint: ((CGPoint, Int) -> [UUID]?)?
    var containsBasket: ((CGPoint) -> Bool)?
    var containsRecordingBar: ((CGPoint) -> Bool)?
    private let basketClick = BasketRightClick()
    private var shortcutPress: BasketRightClick.ShortcutPress?
    private var nativePressID: UInt64 = 0
    private var dragGeneration: Int?
    private var basketGesture: BasketDragGesture?
    private var basketTrigger: MouseButtonID?
    // Only position and process identity. Do not inspect the user's selection
    // on mouse-down or when the panel is merely visible.
    private var pressOrigin: QuickActionOrigin?
    private var browserConfig: MacMouseConfiguration?
    private var browserScan: Task<Void, Never>?

    private func readBrowserToolbar(pid: pid_t, token: UInt64) {
        browserScan?.cancel()
        browserConfig = nil
        browserScan = Task { [weak self] in
            // Avoid querying the browser on short clicks and desktop swipes.
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            guard case .pressed(.middle, _, _, token, .browser, _) = self?.gestureEngine.state else { return }
            let visible = await BrowserToolbar.scan(pid: pid)
            guard let self, !Task.isCancelled, self.pressOrigin?.frontPID == pid,
                  case .pressed(.middle, _, _, token, .browser, let app) = self.gestureEngine.state else { return }
            let config = self.currentConfig.forBrowserWindow(visible,
                bundle: NSRunningApplication(processIdentifier: pid)?.bundleIdentifier)
            if self.deferredPrimary != nil && !config.canOpenTrackpadPanel(in: app) {
                self.trackpad.invalidate()
                self.clearTrackpadHold()
                return
            }
            self.browserConfig = config
        }
    }
    let regionCapture: RegionCapture
    var isRecording: Bool {
        get { radialOverlay.recording }
        set { radialOverlay.recording = newValue }
    }
    var onCaptureFeedback: ((String) -> Void)? {
        get { regionCapture.onFeedback }
        set { regionCapture.onFeedback = newValue }
    }
    var hasScreenAccess = false
    private var trackingOfferClick = false
    private var secondarySource: SecondaryClickSource = .native
    private var unapprovedPress: (point: CGPoint, time: TimeInterval)?

    private var inputs = InputListeners()
    private var gestureTap: CFMachPort?
    private var trackpad = TrackpadPanelPress()
    private var deferredPrimary: CGEvent?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private let gestureEngine = MouseGestureEngine()
    private let desktopSwipe = DesktopSwipeDriver()
    private var dragTracker: DesktopDragTracker?
    // Only integrate deltas when WindowServer pins the absolute position to
    // the down point. Otherwise follow the visible (accelerated) cursor.
    private var pinnedOrigin: Point2D?
    private var pinnedTracker: DesktopDragTracker?
    private let scrollEngine = SmoothScrollEngine()
    private let radialOverlay = RadialPanelOverlayController()

    private var activeHoldTimers: [UInt64: DispatchWorkItem] = [:]
    private var scrollTimer: DispatchSourceTimer?
    private var workspaceObserver: NSObjectProtocol?
    private var currentConfig: MacMouseConfiguration = .default
    private var connectedDevices: [DetectedMouseDevice] = []
    private let allowTapStart: Bool

    public init(allowTapStart: Bool = true, capturePasteboard: NSPasteboard = .general) {
        regionCapture = RegionCapture(pasteboard: capturePasteboard)
        self.allowTapStart = allowTapStart
        basketClick.onSingle = { [weak self] target, point in
            guard let self, self.currentConfig.monitorsBasketClicks,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else { return }
            SystemActionExecutor.replayNativeMouseClick(button: .right, at: point)
        }
        basketClick.onCollect = { [weak self] target in
            guard let self else { return }
            self.dispatchCollection(target, gesture: self.secondarySource == .trackpad ? "双指连按两次" : "双击右键")
        }
        if allowTapStart {
            startObservingAppSwitch()
        }
    }

    public static func access(prompt: Bool = false) -> MouseAccess {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        var options: [String: Any] = [key: prompt]
        #if compiler(>=6.4)
        if #available(macOS 27.3, *) {
            options[kAXTrustedCheckOptionTargetBundleIdentifier as String] = kAXTrustedCheckTargetAllApplications
            let global = AXIsProcessTrustedWithOptions(options as CFDictionary)
            return MouseAccess(trusted: global || AXIsProcessTrusted(), allApplications: global)
        }
        #endif
        return MouseAccess(trusted: AXIsProcessTrustedWithOptions(options as CFDictionary), allApplications: nil)
    }

    public var onAccessChanged: ((MouseAccess) -> Void)?
    private var lastAccess: MouseAccess?
    private var terminated = false
    public var tapIsLive: Bool { inputs.mouse && sessionIsLive }
    var secondaryClickIsLive: Bool { inputs.handlesSecondaryClick && sessionIsLive }
    public var trackpadIsLive: Bool { inputs.trackpad && gestureTapIsLive }
    private var gestureTapIsLive: Bool {
        guard inputs.needsGestureTap, let gestureTap, CFMachPortIsValid(gestureTap) else { return false }
        return sessionIsLive && CGEvent.tapIsEnabled(tap: gestureTap)
    }
    var needsListenerRecovery: Bool { listenerRecovery != .none }
    private var listenerRecovery: InputListeners.Recovery {
        inputs.recovery(sessionIsLive: sessionIsLive, trackpadIsLive: gestureTapIsLive)
    }
    private var sessionIsLive: Bool {
        guard let eventTap, CFMachPortIsValid(eventTap) else { return false }
        return CGEvent.tapIsEnabled(tap: eventTap)
    }

    public func updateConfiguration(_ input: MacMouseConfiguration) {
        let config = input.applyingMousePolicy()
        if config.keys != currentConfig.keys || config.rules != currentConfig.rules
            || config.wheels != currentConfig.wheels || config.panelOverrides != currentConfig.panelOverrides
            || config.usesAppPanels != currentConfig.usesAppPanels || config.sharedTools != currentConfig.sharedTools
            || config.browserTools != currentConfig.browserTools || config.browserShortcuts != currentConfig.browserShortcuts
            || config.customActions != currentConfig.customActions
            || config.preferences.holdDelayMs != currentConfig.preferences.holdDelayMs
            || config.preferences.trackpadHoldDelayMs != currentConfig.preferences.trackpadHoldDelayMs
            || config.preferences.rightHoldCaptureEnabled != currentConfig.preferences.rightHoldCaptureEnabled
            || config.preferences.rightDragThreshold != currentConfig.preferences.rightDragThreshold
            || config.preferences.doubleRightClickToCollect != currentConfig.preferences.doubleRightClickToCollect
            || config.preferences.collectButton != currentConfig.preferences.collectButton
            || config.preferences.collectionSources != currentConfig.preferences.collectionSources {
            resetInFlightInteraction()
        }
        let needsMaskRebuild = (config.binding(for: .left).isPureNative != currentConfig.binding(for: .left).isPureNative)
            || (config.binding(for: .right).isPureNative != currentConfig.binding(for: .right).isPureNative)
            || config.monitorsBasketDrags != currentConfig.monitorsBasketDrags
            || config.monitorsBasketClicks != currentConfig.monitorsBasketClicks
        currentConfig = config
        reconcileTapLifecycle(forceMaskRebuild: needsMaskRebuild)
    }

    public func updateConnectedDevices(_ devices: [DetectedMouseDevice]) {
        connectedDevices = devices
        reconcileTapLifecycle(forceMaskRebuild: false)
    }

    public func reconcileTapLifecycle(forceMaskRebuild: Bool = false) {
        guard !terminated else { return }
        let access = Self.access()
        if lastAccess != access {
            lastAccess = access
            onAccessChanged?(access)
        }
        let gate = DeviceRegistry.evaluateTapGate(devices: connectedDevices, scope: currentConfig.preferences.deviceScope)
        let enabled = currentConfig.preferences.enabled
        let requested = InputListeners.requested(allowTap: allowTapStart, access: access,
                                                 preferences: currentConfig.preferences, devices: gate,
                                                 hasExternalMouse: connectedDevices.contains { $0.isExternalMouse || $0.isHarpeAce })
        let recovery = forceMaskRebuild || requested != inputs ? .session : listenerRecovery
        switch recovery {
        case .session:
            tearDownTapHardware()
            inputs = requested
            if inputs.needsSession { installTap() }
            if inputs.needsGestureTap && sessionIsLive { installGestureTap() }
        case .gesture:
            interruptTrackpadGesture()
            removeGestureTap()
            installGestureTap()
        case .none:
            break
        }
        if inputs.needsSession && !sessionIsLive {
            updateStatus(.tapUnavailable)
            return
        }
        updateStatus(.evaluate(allowTap: allowTapStart, enabled: enabled, access: access,
                               devices: gate, listening: tapIsLive))
    }

    public func stop(reason: String = "已停止") {
        terminated = true
        regionCapture.cancel()
        stopObservingAppSwitch()
        tearDownTapHardware()
        updateStatus(.inactive(reason: reason))
    }

    private func installTap() {
        let mask = inputs.eventMask(for: currentConfig)

        let callback: CGEventTapCallBack = { proxy, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let controller = Unmanaged<EventTapController>.fromOpaque(userInfo).takeUnretainedValue()
            let box = UncheckedCGEventBox(event: event)
            let resultBox: UncheckedCGEventBox? = MainActor.assumeIsolated {
                controller.handleTapEvent(proxy: proxy, type: type, event: box.event).map { UncheckedCGEventBox(event: $0.takeUnretainedValue()) }
            }
            return resultBox.map { Unmanaged.passUnretained($0.event) }
        }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) else {
            return
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        eventTap = tap
        runLoopSource = source
    }

    // Listen passively at HID. An active gesture tap can itself change gesture delivery.
    // Only the existing session tap may intercept a candidate primary button sequence.
    private func installGestureTap() {
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let owner = Unmanaged<EventTapController>.fromOpaque(info).takeUnretainedValue()
            let box = UncheckedCGEventBox(event: event)
            MainActor.assumeIsolated {
                owner.onInputSignal?(type, box.event)
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    owner.interruptTrackpadGesture()
                    Task { @MainActor [weak owner] in owner?.reconcileTapLifecycle() }
                } else if let ns = NSEvent(cgEvent: box.event) {
                    owner.observeTrackpad(ns)
                }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: NSEvent.EventTypeMask([.gesture, .pressure]).rawValue, callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        gestureTap = tap
    }

    private func interruptTrackpadGesture() {
        switch trackpad.phase {
        case .panel:
            cancelTrackpadPanel()
        case .timing:
            trackpad.invalidate()
            clearTrackpadHold()
        case .waiting, .restoring:
            trackpad.invalidate()
        case .idle, .draining:
            trackpad.reset()
        }
    }

    private func removeGestureTap() {
        if let gestureTap { CFMachPortInvalidate(gestureTap) }
        gestureTap = nil
    }

    private func tearDownTapHardware() {
        resetInFlightInteraction()
        removeGestureTap()
        inputs = InputListeners()
        trackpad = TrackpadPanelPress()
        trackingOfferClick = false
        shortcutPress = nil
        basketTrigger = nil
        basketGesture = nil
        nativePressID &+= 1
        dragGeneration = nil
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
    }

    private func resetInFlightInteraction() {
        trackpad.reset()
        deferredPrimary = nil
        unapprovedPress = nil
        secondarySource = .native
        shortcutPress?.cancelled = true
        basketClick.cancel()
        pressOrigin = nil
        browserScan?.cancel()
        browserConfig = nil
        cancelAllTimers()
        _ = applyOutputs(gestureEngine.reset())
        // The overlay closes before the compositor delivers the new frame.
        // Don't copy a newly activated application during that interval.
        if regionCapture.isPresented || regionCapture.capturingGesture { regionCapture.cancel() }
        desktopSwipe.cancel()
        dragTracker = nil
        pinnedOrigin = nil
        pinnedTracker = nil
        scrollEngine.reset()
        stopScrollTimer()
    }

    private func startObservingAppSwitch() {
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // Prevent cross-app key injection or smooth scroll bleed when active app changes.
                self?.resetInFlightInteraction()
            }
        }
    }

    private func stopObservingAppSwitch() {
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            workspaceObserver = nil
        }
    }

    private func handleBasketDrag(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if let trigger = basketTrigger, type == .otherMouseUp || type == .otherMouseDragged,
           resolveButton(type: type, event: event) == trigger {
            if type == .otherMouseUp { basketTrigger = nil }
            return true
        }
        guard currentConfig.monitorsBasketDrags else { return false }
        let prefs = currentConfig.preferences
        let sidePress: Bool
        switch type {
        case .leftMouseDown:
            nativePressID &+= 1
            dragGeneration = nil
            basketGesture = nil
            guard case .idle = gestureEngine.state, !regionCapture.isPresented, !regionCapture.isReadingPage else { return false }
            // The drag pasteboard may still describe a previous Finder drag.
            // Only consider types offered by a NEW session after this press.
            // Defer the IPC until the native click has left the event tap.
            Task { @MainActor [weak self, press = nativePressID] in
                guard let self, self.nativePressID == press else { return }
                self.dragGeneration = NSPasteboard(name: .drag).changeCount
            }
            if prefs.shakeToShowBasket {
                basketGesture = BasketDragGesture(origin: .init(x: event.location.x, y: event.location.y),
                                                  time: ProcessInfo.processInfo.systemUptime)
            }
            return false
        case .leftMouseUp:
            nativePressID &+= 1
            dragGeneration = nil
            basketGesture = nil
            return false
        case .leftMouseDragged:
            guard basketGesture?.update(.init(x: event.location.x, y: event.location.y),
                                        time: ProcessInfo.processInfo.systemUptime) == true else { return false }
            sidePress = false
        case .otherMouseDown:
            guard let trigger = prefs.basketDragButton.button,
                  resolveButton(type: type, event: event) == trigger,
                  CGEventSource.buttonState(.combinedSessionState, button: .left) else { return false }
            sidePress = true
        default: return false
        }
        guard case .idle = gestureEngine.state, let dragGeneration, !regionCapture.isPresented else { return false }
        let pasteboard = NSPasteboard(name: .drag)
        guard pasteboard.changeCount != dragGeneration, pasteboard.types?.contains(.fileURL) == true else { return false }
        let front = NSWorkspace.shared.frontmostApplication
        guard currentConfig.resolveRule(bundleIdentifier: front?.bundleIdentifier,
                                        appName: front?.localizedName)?.gestureEnabled != false else { return false }
        basketGesture = nil
        if sidePress { basketTrigger = prefs.basketDragButton.button }
        onRecognizedInput?(sidePress ? "拖动文件并按侧键" : "左右摇晃文件", "显示中转站")
        Task { @MainActor [weak self] in self?.onBasketDrag?() }
        return sidePress
    }

    private func basketTarget(for event: CGEvent, front: NSRunningApplication?, shortcut: Bool = false) -> BasketRightClick.Target? {
        guard currentConfig.monitorsBasketClicks, let front, case .idle = gestureEngine.state,
              event.flags.intersection(BasketRightClick.ShortcutPress.modifiers).isEmpty
        else { return nil }
        let rule = currentConfig.resolvedRule(for: .init(bundleIdentifier: front.bundleIdentifier, appName: front.localizedName))
        guard rule.gestureEnabled, shortcut || rule.doubleRightClickToCollect else { return nil }
        let sources = currentConfig.preferences.collectionSources
        let point = RegionCapture.appKitPoint(event.location)
        guard containsBasket?(point) != true else { return nil }
        let window = Int(event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent))
        if let ids = pinsAtPoint?(point, window) {
            guard sources.contains(.pins) else { return nil }
            return .init(source: .pins(ids), pid: front.processIdentifier, window: window)
        }
        let pid = event.getIntegerValueField(.eventTargetUnixProcessID)
        guard let source = BasketRightClick.Source(app: front.bundleIdentifier),
              pid <= 0 || pid == front.processIdentifier,
              !regionCapture.containsRecordingOffer(event.location),
              source.allowed(in: sources, finderLayer: {
                  guard let id = CGWindowID(exactly: window), id != kCGNullWindowID,
                        let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [NSDictionary])?.first,
                        info[kCGWindowOwnerPID] as? pid_t == front.processIdentifier else { return nil }
                  return info[kCGWindowLayer] as? Int
              }) else { return nil }
        return .init(source: source, pid: front.processIdentifier, window: window)
    }

    private func dispatchCollection(_ target: BasketRightClick.Target, gesture: @autoclosure () -> String) {
        onRecognizedInput?(gesture(), "收集到中转站")
        // Never read a selection, launch a permission prompt or encode pixels inside the event tap.
        Task { @MainActor [weak self] in
            guard let self, self.secondaryClickIsLive, self.currentConfig.monitorsBasketClicks,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else { return }
            self.onBasketCollect?(target)
        }
    }

    private func finishShortcutIfNeeded(_ type: CGEventType, _ event: CGEvent) -> Bool {
        guard let press = shortcutPress else { return false }
        switch type {
        case .otherMouseDragged, .mouseMoved:
            shortcutPress?.moved(to: event.location)
            return type != .mouseMoved && resolveButton(type: type, event: event) == press.button
        case .otherMouseUp:
            guard resolveButton(type: type, event: event) == press.button else { return false }
            shortcutPress = nil
            if let target = press.finish(at: event.location, time: ProcessInfo.processInfo.systemUptime,
                keyCount: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown),
                pid: NSWorkspace.shared.frontmostApplication?.processIdentifier, flags: event.flags,
                preferences: currentConfig.preferences) {
                dispatchCollection(target, gesture: press.button.title)
            }
            return true
        case .rightMouseDown, .otherMouseDown, .leftMouseDown:
            if resolveButton(type: type, event: event) == press.button { shortcutPress = nil }
            else { shortcutPress?.cancelled = true }
        case .scrollWheel:
            if event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0 { shortcutPress?.cancelled = true }
        default: break
        }
        return false
    }

    private func observeTrackpad(_ event: NSEvent) {
        let wasTiming = trackpad.phase == .timing
        let result = trackpad.observe(event, now: ProcessInfo.processInfo.systemUptime)
        guard inputs.trackpad else { return }
        if wasTiming && trackpad.phase == .restoring {
            // Finger count changed or the hand moved before the deadline.
            // The original down still belongs to the next native drag/up.
            clearTrackpadHold()
        }
        switch result {
        case .startHold: startTrackpadHold()
        case .cancel: cancelTrackpadPanel()
        case .release:
            if let point = CGEvent(source: nil)?.location { finishTrackpadPanel(at: point) }
            else { cancelTrackpadPanel() }
        default: break
        }
    }

    private func startTrackpadHold() {
        guard let down = deferredPrimary, let front = NSWorkspace.shared.frontmostApplication,
              pressOrigin?.frontPID == front.processIdentifier, case .idle = gestureEngine.state,
              !regionCapture.isPresented, !regionCapture.isReadingPage else {
            trackpad.invalidate()
            return
        }
        let context = AppExecutionContext(bundleIdentifier: front.bundleIdentifier, appName: front.localizedName)
        let point = Point2D(x: down.location.x, y: down.location.y)
        let outputs = gestureEngine.handleMouseDown(button: .middle, at: point,
            nowMs: ProcessInfo.processInfo.systemUptime * 1000, config: currentConfig.forTrackpadPanel,
            appContext: context, trackpadInput: true)
        guard case .pressed(.middle, _, _, let token?, let panelContext, _) = gestureEngine.state else {
            trackpad.invalidate()
            return
        }
        if panelContext == .browser && !currentConfig.usesAppPanels {
            readBrowserToolbar(pid: front.processIdentifier, token: token)
        }
        applyOutputs(outputs, originHint: point)
    }

    private func clearTrackpadHold() {
        _ = applyOutputs(gestureEngine.reset())
        browserScan?.cancel()
        browserConfig = nil
        // A cancelled timer can still owe a native primary drag or click.
        if deferredPrimary == nil { pressOrigin = nil }
        pinnedOrigin = nil
        pinnedTracker = nil
    }

    private func cancelTrackpadPanel() {
        trackpad.reset()
        deferredPrimary = nil
        clearTrackpadHold()
    }

    private func finishTrackpadPanel(at location: CGPoint) {
        defer { clearTrackpadHold() }
        guard pressOrigin?.isCurrent == true, !regionCapture.isPresented, !regionCapture.isReadingPage else { return }
        let point = Point2D(x: location.x, y: location.y)
        let release = point == pinnedOrigin ? pinnedTracker?.release(location: point) ?? point : point
        let outputs = gestureEngine.handleMouseUp(button: .middle, at: release, config: browserConfig ?? currentConfig)
        applyOutputs(outputs)
    }

    /// Hit-test only on primary down. A drag may leave the panel or move it.
    private func ownsPrimaryPress(at point: CGPoint) -> Bool {
        regionCapture.containsRecordingOffer(point)
            || (isRecording && containsRecordingBar?(point) == true)
            || containsBasket?(RegionCapture.appKitPoint(point)) == true
    }

    /// Returns true only when the original mouse event must not reach the app.
    private func handleTrackpadButton(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Bool {
        let decision: TrackpadPanelPress.Decision
        switch type {
        case .leftMouseDown:
            trackpad.beginPrimarySequence()
            if trackpad.phase == .panel { return true }
            if deferredPrimary != nil {
                if trackpad.down(at: event.location, now: ProcessInfo.processInfo.systemUptime,
                                 physicalButton: TrackpadPanelPress.isPhysicalButton(event)) == .startHold {
                    startTrackpadHold()
                }
                return true
            }
            guard trackpad.canPress, trackpadIsLive, case .idle = gestureEngine.state,
                  !regionCapture.isPresented, !regionCapture.isReadingPage,
                  !ownsPrimaryPress(at: event.location),
                  event.flags.intersection([.maskControl, .maskCommand, .maskAlternate, .maskShift]).isEmpty,
                  let front = NSWorkspace.shared.frontmostApplication,
                  currentConfig.canOpenTrackpadPanel(in: .init(bundleIdentifier: front.bundleIdentifier,
                                                                appName: front.localizedName)),
                  let original = event.copy() else { return false }
            decision = trackpad.down(at: event.location, now: ProcessInfo.processInfo.systemUptime,
                                      physicalButton: TrackpadPanelPress.isPhysicalButton(event))
            guard decision == .startHold || decision == .deferDown else { return false }
            basketClick.cancel()
            deferredPrimary = original
            pressOrigin = QuickActionOrigin(point: event.location, frontPID: front.processIdentifier)
        case .leftMouseDragged:
            decision = trackpad.drag(to: event.location)
        case .mouseMoved where trackpad.phase == .panel:
            decision = .move
        case .mouseMoved where deferredPrimary != nil:
            let wasTiming = trackpad.phase == .timing
            trackpad.pointerMoved(to: event.location)
            if wasTiming && trackpad.phase == .restoring { clearTrackpadHold() }
            return false
        case .leftMouseUp:
            decision = trackpad.up()
        case .scrollWheel where event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0:
            return false
        case .rightMouseDown, .otherMouseDown, .scrollWheel:
            if trackpad.phase == .panel { cancelTrackpadPanel() }
            else if let original = deferredPrimary {
                if pressOrigin?.isCurrent == true { original.tapPostEvent(proxy) }
                deferredPrimary = nil
                trackpad = TrackpadPanelPress()
                clearTrackpadHold()
            }
            return false
        default: return false
        }

        switch decision {
        case .startHold:
            startTrackpadHold()
            return true
        case .deferDown, .suppress: return true
        case .restoreDown:
            // Post *before* the current event through this very tap, preserving
            // original flags, position, click count, timestamp and device data.
            let original = deferredPrimary
            deferredPrimary = nil
            let current = pressOrigin?.isCurrent == true
            clearTrackpadHold()
            if current { original?.tapPostEvent(proxy) }
            return !current
        case .move:
            guard pressOrigin?.isCurrent == true else { cancelTrackpadPanel(); return true }
            let absolute = Point2D(x: event.location.x, y: event.location.y)
            if absolute != pinnedOrigin { pinnedTracker = nil }
            let tracked = pinnedTracker?.move(location: absolute, dx: event.getDoubleValueField(.mouseEventDeltaX),
                                               dy: event.getDoubleValueField(.mouseEventDeltaY)) ?? absolute
            applyOutputs(gestureEngine.handleMouseMovedOrDragged(button: .middle, at: tracked,
                                                                  config: browserConfig ?? currentConfig))
            event.type = .mouseMoved
            return false
        case .release:
            finishTrackpadPanel(at: event.location)
            return true
        case .cancel:
            cancelTrackpadPanel()
            return true
        case .pass: return false
        }
    }

    private func handleTapEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            onInputSignal?(type, event)
            resetInFlightInteraction()
            // Rebuild after the callback returns. Revocation, device gating and
            // timeouts all go through the same live-status checks as manual refresh.
            Task { @MainActor [weak self] in self?.reconcileTapLifecycle(forceMaskRebuild: true) }
            return Unmanaged.passUnretained(event)
        }

        // Prevent synthetic event recursion (covers replayNativeClick, beginNativeDrag, scroll, shortcuts).
        if event.getIntegerValueField(.eventSourceUserData) == SystemActionExecutor.syntheticEventTag {
            return Unmanaged.passUnretained(event)
        }

        // Stylus events are not trackpad touches.
        let subtype = event.getIntegerValueField(.mouseEventSubtype)
        if subtype == Int64(CGEventMouseSubtype.tabletPoint.rawValue) || subtype == Int64(CGEventMouseSubtype.tabletProximity.rawValue) {
            return Unmanaged.passUnretained(event)
        }
        onInputSignal?(type, event)
        if passToPractice?(type, event) == true { return Unmanaged.passUnretained(event) }
        if finishShortcutIfNeeded(type, event) { return nil }

        // Native drags can arrive at the mouse's full polling rate. No
        // recognizer needs motion between down and up in this state.
        if type == .leftMouseDragged, trackpad.phase == .idle, deferredPrimary == nil,
           basketGesture == nil, currentConfig.binding(for: .left).isPureNative {
            return Unmanaged.passUnretained(event)
        }
        if inputs.trackpad {
            if handleTrackpadButton(proxy: proxy, type: type, event: event) { return nil }
            // Do not route pointer motion to the real mouse a second time. Its
            // middle-drag binding can be a desktop swipe, even during a hold.
            if (trackpad.phase == .panel || deferredPrimary != nil) && event.type == .mouseMoved {
                return Unmanaged.passUnretained(event)
            }
        }
        if type == .leftMouseDown || type == .otherMouseDown ||
            (type == .scrollWheel && event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0) {
            basketClick.cancel()
        }
        guard inputs.routesToMouseEngine(type) else { return Unmanaged.passUnretained(event) }
        // Continuous scrolling is always native. Avoid a foreground app lookup
        // for each sample, after settling trackpad and basket click sequences.
        if type == .scrollWheel, event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 {
            return Unmanaged.passUnretained(event)
        }
        if type == .rightMouseDown { gestureEngine.beginSecondarySequence() }
        if type == .otherMouseDragged, resolveButton(type: type, event: event) == nil {
            return Unmanaged.passUnretained(event)
        }
        if type == .mouseMoved {
            basketClick.moved(to: event.location)
            if case .idle = gestureEngine.state { return Unmanaged.passUnretained(event) }
        }
        if inputs.mouse && handleBasketDrag(type, event) { return nil }
        if currentConfig.binding(for: .left).isPureNative,
           type == .leftMouseDown || type == .leftMouseDragged || type == .leftMouseUp {
            return Unmanaged.passUnretained(event)
        }
        // Keep the entire sequence native for floating controls, even when
        // a custom primary binding would otherwise swallow it.
        switch type {
        case .leftMouseDown:
            trackingOfferClick = ownsPrimaryPress(at: event.location)
            if trackingOfferClick { return Unmanaged.passUnretained(event) }
        case .leftMouseDragged where trackingOfferClick:
            return Unmanaged.passUnretained(event)
        case .leftMouseUp where trackingOfferClick:
            trackingOfferClick = false
            return Unmanaged.passUnretained(event)
        default: break
        }
        // A middle press consumed during a selection still owns its release,
        // even when the right button has already opened the review toolbar.
        let captureTail: Bool
        switch type {
        case .leftMouseUp, .rightMouseUp, .otherMouseUp, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            captureTail = !gestureEngine.pendingCaptureReleases.isEmpty
                && resolveButton(type: type, event: event).map(gestureEngine.pendingCaptureReleases.contains) == true
        default:
            captureTail = false
        }
        // Full-screen selection, review, and text selection own pointer events.
        if !captureTail, case .idle = gestureEngine.state, regionCapture.isPresented || regionCapture.isReadingPage {
            basketClick.cancel()
            return Unmanaged.passUnretained(event)
        }
        // Resolve only on down. The release can follow after both fingers
        // have lifted and the touch/pressure hints have disappeared.
        defer { if type == .rightMouseUp { secondarySource = .native } }
        if type == .rightMouseDown {
            let recentPair = trackpad.secondaryContact.recentlyPressed(at: ProcessInfo.processInfo.systemUptime)
            secondarySource = inputs.secondarySource(for: event, recentPair: recentPair)
            if case .idle = gestureEngine.state, containsBasket?(RegionCapture.appKitPoint(event.location)) == true {
                secondarySource = .native
            }
            if secondarySource == .native {
                basketClick.cancel()
                return Unmanaged.passUnretained(event)
            }
        } else if (type == .rightMouseDragged || type == .rightMouseUp), !captureTail, secondarySource == .native {
            return Unmanaged.passUnretained(event)
        }
        let right = currentConfig.binding(for: .right)
        let front = NSWorkspace.shared.frontmostApplication
        let appContext = AppExecutionContext(bundleIdentifier: front?.bundleIdentifier, appName: front?.localizedName)
        if type == .otherMouseDown, case .idle = gestureEngine.state,
           shortcutPress == nil, let button = resolveButton(type: type, event: event),
           BasketRightClick.ShortcutPress.matches(button, flags: event.flags, preferences: currentConfig.preferences),
           !CGEventSource.buttonState(.combinedSessionState, button: .left),
           let hit = basketTarget(for: event, front: front, shortcut: true) {
            basketClick.cancel()
            shortcutPress = .init(button: button, target: hit, point: event.location, time: ProcessInfo.processInfo.systemUptime,
                                  keyCount: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown))
            return nil
        }
        // Keep the entire native sequence, even if the modifier is released before mouse-up.
        if type == .rightMouseDown, case .idle = gestureEngine.state,
           !event.flags.intersection(BasketRightClick.ShortcutPress.modifiers).isEmpty {
            basketClick.cancel()
            secondarySource = .native
            return Unmanaged.passUnretained(event)
        }
        let target = type == .rightMouseDown ? basketTarget(for: event, front: front) : nil
        if type == .rightMouseDown {
            let canCapture = currentConfig.resolvedRule(for: appContext).rightHoldCaptureEnabled
            unapprovedPress = secondarySource == .trackpad && !hasScreenAccess && canCapture
                ? (event.location, ProcessInfo.processInfo.systemUptime) : nil
            if !canCapture, target == nil, case .idle = gestureEngine.state {
                basketClick.cancel()
                secondarySource = .native
                return Unmanaged.passUnretained(event)
            }
            basketClick.start(target, at: .init(x: event.location.x, y: event.location.y),
                              time: ProcessInfo.processInfo.systemUptime, interval: NSEvent.doubleClickInterval,
                              keyCount: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown),
                              input: secondarySource, tolerance: Double(currentConfig.preferences.rightDragThreshold))
        } else if type == .rightMouseUp, let press = unapprovedPress {
            unapprovedPress = nil
            // Keep native clicks and basket collection available. Only explain
            // the missing permission after an attempted stationary hold.
            if ProcessInfo.processInfo.systemUptime - press.time >= Double(currentConfig.preferences.trackpadHoldDelayMs) / 1000,
               hypot(press.point.x - event.location.x, press.point.y - event.location.y) < Double(currentConfig.preferences.rightDragThreshold) {
                Task { @MainActor [weak self] in
                    guard let self, self.secondaryClickIsLive, !self.hasScreenAccess else { return }
                    self.onCaptureFeedback?("双指长按框选需要截屏权限。请在 Mouseaim「通用」中允许截屏与录屏。")
                }
            }
        }
        if type == .rightMouseDown, right.hold == "region", !hasScreenAccess,
           right.click == "native", right.drag == "native", target == nil {
            // Until the user authorizes screen capture, Finder and other
            // apps receive the actual press immediately, including modifiers.
            return Unmanaged.passUnretained(event)
        }
        if let ownID = Bundle.main.bundleIdentifier, appContext.bundleIdentifier == ownID {
            // Preserve the ability to undo an accidental primary/secondary button remap.
            switch type {
            case .rightMouseDown, .rightMouseDragged, .rightMouseUp:
                if target == nil, case .idle = gestureEngine.state,
                   right.hold != "region" || right.click != "native" { return Unmanaged.passUnretained(event) }
            case .leftMouseDown, .leftMouseDragged, .leftMouseUp:
                return Unmanaged.passUnretained(event)
            default: break
            }
        }

        switch type {
        case .scrollWheel:
            // PinCanvas handles the real wheel event. Do not smooth or re-post
            // it later, when the pointer might already be over another image.
            if let pinsAtPoint, pinsAtPoint(RegionCapture.appKitPoint(event.location),
                Int(event.getIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent))) != nil {
                return Unmanaged.passUnretained(event)
            }
            let deltaY = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis1))
            let deltaX = Double(event.getIntegerValueField(.scrollWheelEventDeltaAxis2))
            let decision = scrollEngine.ingest(
                ScrollInput(deltaY: deltaY, deltaX: deltaX, isContinuous: false),
                config: currentConfig,
                appContext: appContext
            )
            switch decision {
            case .passThrough:
                return Unmanaged.passUnretained(event)
            case .emitImmediate(let py, let px):
                SystemActionExecutor.postSmoothScrollDelta(deltaY: py, deltaX: px)
                return nil
            case .enqueueSmooth:
                ensureScrollTimerRunning()
                return nil
            }

        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard let button = resolveButton(type: type, event: event) else {
                return Unmanaged.passUnretained(event)
            }
            let loc = event.location
            let nowMs = ProcessInfo.processInfo.systemUptime * 1000.0
            let outputs = gestureEngine.handleMouseDown(
                button: button,
                at: Point2D(x: loc.x, y: loc.y),
                nowMs: nowMs,
                config: currentConfig,
                appContext: appContext,
                trackNativeClick: target != nil,
                allowRegion: hasScreenAccess,
                trackpadInput: button == .right && secondarySource == .trackpad
            )
            if case .pressed(let active, _, _, _, _, _) = gestureEngine.state, active == button {
                browserScan?.cancel()
                browserConfig = nil
                let binding = currentConfig.binding(for: button)
                if binding.hold == "panel", !currentConfig.usesAppPanels,
                   let front, BrowserFamily.match(front.bundleIdentifier) != nil,
                   case .pressed(.middle, _, _, let token?, .browser, _) = gestureEngine.state {
                    readBrowserToolbar(pid: front.processIdentifier, token: token)
                }
                pressOrigin = front.map { QuickActionOrigin(point: loc, frontPID: $0.processIdentifier) }
                pinnedOrigin = nil
                pinnedTracker = nil
                if binding.drag == "spaces" {
                    if binding.usesDesktopSwipe { desktopSwipe.prepare(speedPercent: binding.desktopSpeed) }
                    dragTracker = DesktopDragTracker(origin: Point2D(x: loc.x, y: loc.y))
                } else {
                    dragTracker = nil
                }
            }
            return applyOutputs(outputs, originHint: Point2D(x: loc.x, y: loc.y)) ? nil : Unmanaged.passUnretained(event)

        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .mouseMoved:
            if case .idle = gestureEngine.state {
                return captureTail ? nil : Unmanaged.passUnretained(event)
            }
            let button = (type == .mouseMoved) ? nil : resolveButton(type: type, event: event)
            if let button, !captureTail {
                switch gestureEngine.state {
                case .pressed(let active, _, _, _, _, _), .dragging(let active, _, _, _, _, _, _):
                    if button != active { return Unmanaged.passUnretained(event) }
                default: break
                }
            }
            let loc = event.location
            let absolute = Point2D(x: loc.x, y: loc.y)
            if absolute != pinnedOrigin { pinnedTracker = nil }
            let tracked = pinnedTracker?.move(
                location: absolute,
                dx: event.getDoubleValueField(.mouseEventDeltaX),
                dy: event.getDoubleValueField(.mouseEventDeltaY)
            ) ?? dragTracker?.move(
                location: absolute,
                dx: event.getDoubleValueField(.mouseEventDeltaX),
                dy: event.getDoubleValueField(.mouseEventDeltaY)
            )
            let outputs = gestureEngine.handleMouseMovedOrDragged(
                button: button,
                at: tracked ?? absolute,
                config: currentConfig,
                appContext: appContext
            )
            let consumed = applyOutputs(outputs)
            // Keep the real pointer moving over the tools. The underlying
            // application should never receive a drag without its mouseDown.
            switch gestureEngine.state {
            case .holdingPanel, .middleHeld, .regionArmed, .selectingRegion:
                if consumed {
                    event.type = .mouseMoved
                    return Unmanaged.passUnretained(event)
                }
            default: break
            }
            return consumed ? nil : Unmanaged.passUnretained(event)

        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            guard let button = resolveButton(type: type, event: event) else {
                return Unmanaged.passUnretained(event)
            }
            let loc = event.location
            let absolute = Point2D(x: loc.x, y: loc.y)
            let before = gestureEngine.state
            let release = (absolute == pinnedOrigin ? pinnedTracker?.release(location: absolute) : nil)
                ?? dragTracker?.release(location: absolute) ?? absolute
            var outputs = gestureEngine.handleMouseUp(
                button: button,
                at: release,
                config: browserConfig ?? currentConfig,
                appContext: appContext,
                hasSnappedWindow: button == .right && regionCapture.retainsSnap(at: CGPoint(x: release.x, y: release.y)),
                nowMs: ProcessInfo.processInfo.systemUptime * 1000
            )
            if button == .right {
                basketClick.resolve(&outputs, before: before, at: absolute, time: ProcessInfo.processInfo.systemUptime,
                                    pid: front?.processIdentifier,
                                    keyCount: CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown))
            }
            if case .idle = gestureEngine.state {
                dragTracker = nil
                pinnedTracker = nil
                pinnedOrigin = nil
            }
            let consumed = applyOutputs(outputs, gestureState: before)
            if case .idle = gestureEngine.state {
                pressOrigin = nil
                browserScan?.cancel()
                browserConfig = nil
            }
            return consumed ? nil : Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    @discardableResult
    private func applyOutputs(_ outputs: [GestureEngineOutput], originHint: Point2D? = nil,
                              gestureState: MouseGestureEngine.State? = nil) -> Bool {
        var shouldConsume = false
        for output in outputs {
            switch output {
            case .passThrough:
                break
            case .consume:
                shouldConsume = true
            case .scheduleHoldTimer(let token, let delayMs):
                let origin = originHint ?? Point2D(x: 0, y: 0)
                let item = DispatchWorkItem { [weak self] in
                    Task { @MainActor in
                        guard let self else { return }
                        self.activeHoldTimers.removeValue(forKey: token)
                        let visibleBounds = RadialPanelOverlayController.visibleCGBounds(for: origin)
                        let before = self.gestureEngine.state
                        guard case .pressed(_, _, _, token, _, _) = before else { return }
                        var config = self.browserConfig ?? self.currentConfig
                        if self.deferredPrimary != nil {
                            guard self.trackpadIsLive else {
                                self.interruptTrackpadGesture()
                                return
                            }
                            guard self.pressOrigin?.isCurrent == true,
                                  !self.regionCapture.isPresented, !self.regionCapture.isReadingPage,
                                  self.trackpad.open() else {
                                self.resetInFlightInteraction()
                                return
                            }
                            config = config.forTrackpadPanel
                            self.deferredPrimary = nil
                        }
                        let firedOutputs = self.gestureEngine.handleHoldTimerFired(
                            token: token,
                            config: config,
                            visibleBounds: visibleBounds,
                            trackpadSecondary: self.secondarySource == .trackpad
                        )
                        switch self.gestureEngine.state {
                        case .regionArmed, .selectingRegion, .holdingPanel, .middleHeld:
                            self.dragTracker = nil
                            self.pinnedOrigin = origin
                            self.pinnedTracker = DesktopDragTracker(origin: origin)
                        default:
                            if !firedOutputs.isEmpty { self.dragTracker = nil }
                        }
                        _ = self.applyOutputs(firedOutputs, gestureState: before)
                    }
                }
                activeHoldTimers[token] = item
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs), execute: item)
            case .cancelHoldTimer(let token):
                activeHoldTimers.removeValue(forKey: token)?.cancel()
            case .executeAction(let actionID, _):
                if let onRecognizedInput {
                    let gesture: String
                    switch gestureState {
                    case .pressed(let button, _, _, _, _, _):
                        if case .holdFired = gestureEngine.state { gesture = button.title + "长按" }
                        else { gesture = button.title + "单击" }
                    case .dragging(_, _, _, _, let direction, _, _):
                        gesture = direction == .left ? "中键左拖" : "中键右拖"
                    case .middleHeld:
                        gesture = gestureEngine.lastReleaseWasHoldUp ? "中键长按后上滑" : "中键长按"
                    case .holdingPanel where gestureEngine.lastReleaseWasHoldUp:
                        gesture = "中键长按后上滑"
                    default: gesture = "快捷面板"
                    }
                    // Custom action names, shortcut text and extension labels may contain private data.
                    let title = ActionCatalog.builtInByID[actionID]?.title
                        ?? configSnapshotLabel(for: actionID)
                    onRecognizedInput(gesture, title)
                }
                let configSnapshot = currentConfig
                let finderHandler = onFinderActionRequested
                let origin = pressOrigin
                // Dispatch off CGEventTapCallBack so slow UI/AppleEvent actions never block or time out the tap!
                Task { @MainActor in
                    guard origin?.isCurrent != false else { return }
                    SystemActionExecutor.execute(
                        actionID: actionID,
                        config: configSnapshot,
                        onFinderAction: { finderHandler?($0, origin) }
                    )
                }
            case .replayNativeClick(let button, let location):
                SystemActionExecutor.replayNativeMouseClick(button: button, at: location)
            case .beginNativeDrag(let button, let downAt):
                SystemActionExecutor.postNativeMouseDown(button: button, at: downAt)
            case .panDelta(let dx, let dy):
                SystemActionExecutor.postSmoothScrollDelta(deltaY: dy * 1.4, deltaX: dx * 1.4)
            case .spaceSwipe(let phase, let displacement):
                if phase == .began, let onRecognizedInput {
                    let id = displacement < 0 ? "prev" : "next"
                    let left = currentConfig.binding(for: .middle).left == id
                    onRecognizedInput(left ? "中键左拖" : "中键右拖", ActionCatalog.builtInByID[id]?.title ?? "切换桌面")
                }
                if let action = desktopSwipe.handle(phase, displacement: -displacement) {
                    SystemActionExecutor.execute(actionID: action, config: currentConfig, onFinderAction: nil)
                }
            case .beginCapture(let point):
                onRecognizedInput?(secondarySource == .trackpad ? "双指长按" : "右键长按后拖动", "框选截屏")
                regionCapture.begin(at: CGPoint(x: point.x, y: point.y), trackpad: secondarySource == .trackpad,
                                    immediate: currentConfig.preferences.copyScreenshotImmediately)
            case .continueCaptureWithPrimary:
                regionCapture.continueWithPrimaryButton()
            case .setRecordingIntent(let recording):
                onRecognizedInput?("框选时点中键", recording ? "区域录屏" : "框选截屏")
                regionCapture.setRecordingIntent(recording)
            case .updateCapture(let point):
                regionCapture.update(to: CGPoint(x: point.x, y: point.y))
            case .finishCapture(let point):
                regionCapture.finish(at: CGPoint(x: point.x, y: point.y))
            case .cancelCapture:
                regionCapture.cancel()
            case .openRadialPanel(let center, let context):
                guard let layout = gestureEngine.activePanelLayout else { continue }
                onRecognizedInput?(trackpad.phase == .panel ? "三指长按" : "中键长按", "快捷面板")
                radialOverlay.show(centeredAt: center, context: context, layout: layout,
                                   customActions: currentConfig.customActions)
                onPanelOpened?()
            case .updateRadialPanelHighlight(let slotIndex):
                radialOverlay.updateHighlight(slotIndex)
            case .closeRadialPanel:
                radialOverlay.dismiss()
            }
        }
        return shouldConsume
    }

    private func configSnapshotLabel(for id: String) -> String {
        if id.hasPrefix("kbd-") { return "已停用" }
        if BrowserTool(id: id) != nil { return "浏览器扩展" }
        return currentConfig.customActions[id]?.type.rawValue ?? "自定义动作"
    }

    private func ensureScrollTimerRunning() {
        guard scrollTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(16))
        timer.setEventHandler { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if let step = self.scrollEngine.step(inertia: self.currentConfig.preferences.scrollInertia) {
                    SystemActionExecutor.postSmoothScrollDelta(deltaY: step.deltaY, deltaX: step.deltaX)
                } else {
                    self.stopScrollTimer()
                }
            }
        }
        timer.resume()
        scrollTimer = timer
    }

    private func stopScrollTimer() {
        scrollTimer?.cancel()
        scrollTimer = nil
    }

    private func cancelAllTimers() {
        for item in activeHoldTimers.values {
            item.cancel()
        }
        activeHoldTimers.removeAll()
    }

    private func resolveButton(type: CGEventType, event: CGEvent) -> MouseButtonID? {
        switch type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged:
            return .left
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged:
            return .right
        default:
            let num = event.getIntegerValueField(.mouseEventButtonNumber)
            return MouseButtonID.from(cgButtonNumber: num)
        }
    }

    private var reportedTrackpad = false
    private var reportedSecondary = false
    private func updateStatus(_ newStatus: EventTapStatus) {
        if status != newStatus || reportedTrackpad != trackpadIsLive || reportedSecondary != secondaryClickIsLive {
            reportedTrackpad = trackpadIsLive
            reportedSecondary = secondaryClickIsLive
            status = newStatus
            onStatusChanged?(newStatus)
        }
    }
}
