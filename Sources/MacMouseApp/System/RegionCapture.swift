import AppKit
import MacMouseCore
import ImageIO
import SwiftUI
import ScreenCaptureKit
import UniformTypeIdentifiers

struct QuickActionOrigin: Sendable {
    let point: CGPoint
    let frontPID: pid_t

    @MainActor static var current: Self? {
        guard let point = CGEvent(source: nil)?.location,
              let front = NSWorkspace.shared.frontmostApplication else { return nil }
        return Self(point: point, frontPID: front.processIdentifier)
    }

    @MainActor var isCurrent: Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == frontPID
    }
}

/// All public coordinates use CGEvent.location (global, y down, logical points).
@MainActor
final class RegionCapture {
    var onFeedback: ((String) -> Void)?
    private let pasteboard: NSPasteboard
    private var anchor: CGPoint?
    private var panels: [SelectionPanel] = []
    private var pending: Task<Void, Never>?
    private(set) var capturingGesture = false
    private var generation = 0

    private let offer = RecordingOffer()
    var onScreenshot: ((Data, CGPoint, Int) -> ScreenshotPins.Delivery)?
    var onBeginSelection: (() -> Set<CGWindowID>)?
    var onEndSelection: (() -> Void)?
    var containsPin: ((CGPoint) -> Bool)?
    private var hiddenPins: Set<CGWindowID> = []
    var onAddToBasket: ((Data, UUID?) -> Void)? {
        didSet { if onAddToBasket == nil && oldValue != nil { offer.dismiss() } }
    }
    var onAddRecordingToBasket: ((URL) -> Void)?

    func recordingBasketAction(for url: URL) -> (() -> Void)? {
        guard onAddRecordingToBasket != nil else { return nil }
        return { [weak self] in self?.onAddRecordingToBasket?(url) }
    }

    func offerRecording(_ area: CGRect, copied: Bool, open: @escaping () -> Void, gif: @escaping () -> Void,
                        copy: @escaping () -> Void,
                        add: (() -> Void)?) -> Bool {
        let point = CGEvent(source: nil)?.location ?? area.origin
        return offer.show(area: area, endPoint: point, status: copied ? "录屏已保存并复制" : "录屏已保存，未复制",
                          open: open, gif: gif, copy: copied ? nil : copy, add: add)
    }
    private let page = LivePageText()
    let translation = SelectionTranslation()
    private var recordingIntent = false
    var isRecording = false {
        didSet { if isRecording { offer.dismiss() } }
    }
    private var candidate: CaptureWindow?
    private var snap: WindowSnap?
    private var snapTimer: Task<Void, Never>?
    private var lastPoint: CGPoint?
    private var reviewWindow: CaptureWindow?
    private var input: SelectionInput = .primary

    var isReadingPage: Bool { page.isPresented }
    var hasSnappedWindow: Bool { snap?.isSnapped == true }
    /// Mouse-up may contain a final movement that wasn't delivered as a drag.
    /// Only an already visible snap can survive release.
    func retainsSnap(at point: CGPoint) -> Bool {
        guard var snap, snap.isSnapped else { return false }
        return snap.update(to: point)
    }
    func containsRecordingOffer(_ point: CGPoint) -> Bool {
        offer.contains(point) || containsPin?(Self.appKitPoint(point)) == true
    }

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        page.onTranslate = { [weak self] text, location in
            self?.translation.show(text, at: location)
        }
        page.onFeedback = { [weak self] message in self?.onFeedback?(message) }
    }

    // Keep the release behavior for the whole selection, including a handoff
    // to a primary drag or a redraw. Only the physical shortcut hints change.
    enum Mode: Equatable {
        case gesture(immediate: Bool), copy, record, translate, fallbackTranslation, ocr

        var isGesture: Bool {
            if case .gesture = self { return true }
            return false
        }

        var capturesOnRelease: Bool { self == .copy || self == .gesture(immediate: true) }
        func recordingOffer(at end: CGPoint?) -> CGPoint? { isGesture ? end : nil }
    }
    var requiresScreenshotReview: () -> Bool = { false }
    var onRecord: ((CGRect) -> Void)?
    private var mode: Mode = .copy
    private var actions: CaptureActionPanel?
    private var reviewedArea: CGRect?
    var isPresented: Bool { !panels.isEmpty }

    func gestureMode(immediate: Bool) -> Mode {
        // Drafts don't show a post-capture offer. Keep recording available
        // without copying or archiving unedited pixels.
        .gesture(immediate: immediate && !requiresScreenshotReview())
    }

    func begin(at point: CGPoint, trackpad: Bool, immediate: Bool) {
        guard prepare(gestureMode(immediate: immediate), origin: point) else { return }
        input = trackpad ? .trackpad : .mouse
        anchor = point
        update(to: point)
    }

    /// A stationary secondary release hands the existing overlay to AppKit.
    /// Nothing is captured until the user draws a new selection.
    func continueWithPrimaryButton() {
        guard input == .trackpad, let anchor, isPresented else { return }
        resetSnap()
        self.anchor = nil
        input = .primary
        update(to: anchor)
        acceptClicks()
    }

    func setRecordingIntent(_ enabled: Bool) {
        guard input == .mouse, anchor != nil else { return }
        recordingIntent = enabled
        if let point = lastPoint { update(to: point) }
    }

    func selectWithLeftButton(_ mode: Mode) {
        guard prepare(mode) else { return }
        let cursor = CGEvent(source: nil)?.location ?? .zero
        update(to: cursor)
        acceptClicks()
    }

    /// Lock the target before dismissing panels or waiting for the compositor.
    /// CGEvent and CGDisplayBounds both use global, top-left logical coordinates.
    func captureDisplayAtPointer(record: Bool) {
        guard let point = CGEvent(source: nil)?.location,
              let display = Self.display(containing: point) else {
            onFeedback?("找不到鼠标所在的显示器，请重试。")
            return
        }
        let frame = CGDisplayBounds(display)
        cancel()
        if record {
            // The recorder enters its cancellable preparation state immediately.
            onRecord?(frame)
            return
        }
        let stamp = pasteboard.changeCount
        let excluded = onBeginSelection?() ?? []
        let version = generation
        pending = Task { [weak self] in
            // Wait for the wheel or menu to disappear before grabbing the frame.
            do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            await self.copyRegion(frame, excluding: excluded, ifUnchanged: stamp, displayID: display)
            if self.generation == version { self.onEndSelection?() }
        }
    }

    nonisolated static func display(containing point: CGPoint) -> CGDirectDisplayID? {
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count > 0,
              CGDisplayBounds(display).contains(point) else { return nil }
        return display
    }

    /// Use the press point, not the tool button at mouse-up. AX is queried
    /// once, after the choice was made, without issuing a Copy command.
    func translateObject(at origin: QuickActionOrigin?) {
        cancel()
        guard let origin, origin.isCurrent else {
            onFeedback?("前台应用已切换，请重新选择。")
            return
        }
        pending = Task { [weak self] in
            // Let the non-activating toolbar leave the accessibility hierarchy.
            do { try await Task.sleep(for: .milliseconds(70)) } catch { return }
            let target = await TranslationTarget.resolve(at: origin.point, frontPID: origin.frontPID)
            guard let self, !Task.isCancelled, origin.isCurrent else { return }
            switch target {
            case .text(let text):
                self.translation.show(text, at: Self.appKitPoint(origin.point))
            case .protected:
                self.onFeedback?("已跳过受保护的内容。")
            case .unavailable, .webSurface, .webImage:
                self.offerManualTranslation()
            case .image(let frame):
                guard CGPreflightScreenCaptureAccess() else {
                    self.onFeedback?("翻译图片需要录屏权限。请在「通用」中允许截屏与录屏。")
                    return
                }
                guard let window = CaptureWindow.at(origin.point), window.pid == origin.frontPID,
                      let area = TextCaptureGeometry.imageRegion(frame, at: origin.point, window: window.frame)
                else { self.offerManualTranslation(); return }
                do {
                    let image = try await Self.captureImage(in: area, excluding: [], displayID: nil, onlyWindow: window)
                    try Task.checkCancellation()
                    guard origin.isCurrent else { return }
                    let text = try await LivePageText.recognize(image)
                    try Task.checkCancellation()
                    guard origin.isCurrent else { return }
                    self.translation.show(text, at: Self.appKitPoint(origin.point))
                } catch {
                    if !Task.isCancelled && origin.isCurrent { self.offerManualTranslation() }
                }
            }
        }
    }

    private func offerManualTranslation() {
        guard CGPreflightScreenCaptureAccess() else {
            onFeedback?("未读到已选文字。要框选翻译，请先允许截屏与录屏。")
            return
        }
        selectWithLeftButton(.fallbackTranslation)
    }

    static func appKitPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - point.y)
    }

    /// No screenshot is requested until the user releases the left button.
    /// The recognizer and result window receive only the cropped pixels.
    private func readText(in rect: CGRect, excluding ids: Set<CGWindowID>, near point: CGPoint, ocr: Bool) {
        let location = Self.appKitPoint(point)
        pending = Task { [weak self] in
            do {
                let image = try await Self.captureImage(in: rect, excluding: ids, displayID: nil)
                try Task.checkCancellation()
                if ocr {
                    let screens = NSScreen.screens
                    let frames = screens.map { screen in
                        CGRect(origin: Self.appKitPoint(CGPoint(x: screen.frame.minX, y: screen.frame.maxY)),
                               size: screen.frame.size)
                    }
                    guard let index = TextCaptureGeometry.preferredDisplay(for: rect, displays: frames)
                    else { throw CaptureFailure.invalidArea }
                    self?.page.show(image, in: rect, on: screens[index])
                } else {
                    let text = try await LivePageText.recognize(image)
                    try Task.checkCancellation()
                    self?.translation.show(text, at: location)
                }
            } catch {
                if !Task.isCancelled { self?.onFeedback?("未能识别选区文字，请检查录屏权限或重新框选。") }
            }
        }
    }

    private func prepare(_ mode: Mode, origin: CGPoint? = nil) -> Bool {
        cancel()
        guard CGPreflightScreenCaptureAccess() else {
            onFeedback?("请在「隐私与安全 → 录屏与系统录音」允许 Mouseaim 截屏。")
            return false
        }
        let screens = NSScreen.screens
        guard let primary = screens.first else { return false }
        self.mode = mode
        if mode.isGesture || mode == .copy || mode == .record { hiddenPins = onBeginSelection?() ?? [] }
        if let origin { beginSnap(at: origin) }
        panels = screens.map { screen in
            let panel = SelectionPanel(display: screen.frame, primaryHeight: primary.frame.height)
            panel.owner = self
            panel.orderFrontRegardless()
            return panel
        }
        return true
    }

    private func acceptClicks() {
        for panel in panels {
            panel.ignoresMouseEvents = false
            panel.invalidateCursorRects(for: panel.overlay)
        }
        let target = panels.first { $0.frame.contains(NSEvent.mouseLocation) } ?? panels.first
        target?.makeKey()
    }

    fileprivate func startOver(at point: CGPoint) {
        actions?.orderOut(nil)
        actions = nil
        reviewedArea = nil
        input = .primary
        beginSnap(at: point)
        anchor = point
        update(to: point)
    }

    private func beginSnap(at origin: CGPoint) {
        resetSnap()
        guard mode.isGesture, let window = CaptureWindow.at(origin) else { return }
        candidate = window
        snap = WindowSnap(origin: origin, window: window.frame)
    }

    private func resetSnap() {
        snapTimer?.cancel()
        snapTimer = nil
        candidate = nil
        reviewWindow = nil
        snap = nil
    }

    func update(to point: CGPoint) {
        guard reviewedArea == nil else { return }
        lastPoint = point
        let deadline = snap?.pendingDeadline
        snap?.update(to: point)
        if deadline != snap?.pendingDeadline {
            snapTimer?.cancel()
            if let next = snap?.pendingDeadline {
                snapTimer = Task { [weak self] in
                    do {
                        while next > ProcessInfo.processInfo.systemUptime {
                            try await Task.sleep(for: .seconds(max(0, next - ProcessInfo.processInfo.systemUptime)))
                        }
                    } catch { return }
                    guard let self, !Task.isCancelled, self.snap?.pendingDeadline == next,
                          let last = self.lastPoint, self.anchor != nil else { return }
                    self.update(to: last)
                }
            }
        }
        let rect = (hasSnappedWindow ? candidate?.frame : nil) ?? anchor.map { Self.selection(from: $0, to: point) } ?? .zero
        let style: SelectionStyle
        if mode == .translate { style = .translation }
        else if mode == .fallbackTranslation { style = .fallbackTranslation }
        else if mode == .ocr { style = .ocr }
        else if recordingIntent { style = .recording }
        else if case .gesture(let immediate) = mode { style = .gesture(input, immediate: immediate) }
        else { style = .normal }
        for panel in panels {
            panel.overlay.update(rect: rect, pointer: point, style: style, window: hasSnappedWindow,
                                 waiting: snap?.pendingDeadline != nil)
        }
    }

    func finish(at point: CGPoint) {
        guard let anchor else { return }
        let window = retainsSnap(at: point) ? candidate : nil
        let rect = window?.frame ?? Self.selection(from: anchor, to: point)
        guard rect.width >= 2, rect.height >= 2 else { cancel(); return }
        self.anchor = nil
        resetSnap()
        lastPoint = point
        reviewWindow = window
        reviewedArea = rect
        if recordingIntent {
            dismiss()
            startRecording(rect)
            return
        }
        if mode == .translate || mode == .fallbackTranslation || mode == .ocr {
            let ids = overlayIDs
            dismiss()
            readText(in: rect, excluding: ids, near: point, ocr: mode == .ocr)
            return
        }
        if mode.capturesOnRelease {
            confirm(record: false)
            return
        }
        for panel in panels { panel.overlay.update(rect: rect, pointer: nil, window: window != nil) }
        acceptClicks()
        let toolbar = CaptureActionPanel(area: rect, endPoint: point, recording: mode == .record, owner: self)
        actions = toolbar
        toolbar.orderFrontRegardless()
    }

    private var overlayIDs: Set<CGWindowID> {
        Set((panels.map { $0.windowNumber } + [actions?.windowNumber].compactMap { $0 })
            .compactMap { CGWindowID(exactly: $0) })
    }

    private func recordable(_ area: CGRect) -> Bool {
        area.width >= 16 && area.height >= 16 && NSScreen.screens.contains { screen in
            guard let id = screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayBounds(id.uint32Value).contains(area)
        }
    }

    private func startRecording(_ area: CGRect) {
        guard recordable(area) else {
            onFeedback?("录屏需要在同一块显示器内选取至少 16 × 16 点。")
            return
        }
        onRecord?(area)
    }

    fileprivate func confirmDefault() { confirm(record: mode == .record) }

    func confirm(record: Bool) {
        guard let rect = reviewedArea else { return }
        if record {
            guard recordable(rect) else { actions?.showWarning(); return }
            dismiss()
            startRecording(rect)
            return
        }
        let windows = overlayIDs.union(hiddenPins)
        let window = reviewWindow
        let point = mode.recordingOffer(at: lastPoint)
        // Keep pins off the desktop until the compositor has delivered the frame.
        // A just-restored window can be missing from the shareable content list.
        dismiss(restoringPins: false)
        capturingGesture = mode.isGesture
        let version = generation
        let stamp = pasteboard.changeCount
        pending = Task { [weak self] in
            guard !Task.isCancelled, let self else { return }
            await self.copyRegion(rect, excluding: windows, ifUnchanged: stamp,
                                  window: window, offerRecordingAt: point)
            if self.generation == version {
                self.capturingGesture = false
                self.onEndSelection?()
            }
        }
    }

    func cancel() {
        generation &+= 1
        capturingGesture = false
        pending?.cancel()
        pending = nil
        offer.dismiss()
        page.dismiss()
        translation.dismiss()
        dismiss()
    }

    private func dismiss(restoringPins: Bool = true) {
        hiddenPins = []
        if restoringPins { onEndSelection?() }
        anchor = nil
        lastPoint = nil
        input = .primary
        recordingIntent = false
        resetSnap()
        reviewedArea = nil
        actions?.orderOut(nil)
        actions = nil
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
    }

    nonisolated static func selection(from start: CGPoint, to end: CGPoint) -> CGRect {
        let a = CGPoint(x: start.x.rounded(), y: start.y.rounded())
        let b = CGPoint(x: end.x.rounded(), y: end.y.rounded())
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// May also be exercised with a disposable, named NSPasteboard.
    @discardableResult
    func copyRegion(_ rect: CGRect, excluding windows: Set<CGWindowID> = [], ifUnchanged stamp: Int? = nil,
                    displayID: CGDirectDisplayID? = nil, window: CaptureWindow? = nil,
                    showSuccess: Bool = true, offerRecordingAt point: CGPoint? = nil) async -> Bool {
        guard !Task.isCancelled, !rect.isEmpty, !rect.isInfinite,
              rect.width.isFinite, rect.height.isFinite else { return false }
        guard CGPreflightScreenCaptureAccess() else {
            onFeedback?("请在「隐私与安全 → 录屏与系统录音」允许 Mouseaim 截屏。")
            return false
        }
        let version = generation
        let original = stamp ?? pasteboard.changeCount
        do {
            let png = try await Self.capturePNG(in: rect.integral, excluding: windows, displayID: displayID, window: window)
            guard !Task.isCancelled, generation == version else { return false }
            if let onScreenshot {
                let center = Self.appKitPoint(CGPoint(x: rect.midX, y: rect.midY))
                let delivery = onScreenshot(png, center, original)
                if showSuccess, let image = delivery.image {
                    presentOffer(rect, point: point, image: image, copied: delivery.copied,
                                 pin: delivery.pin, batch: delivery.batch)
                }
                return delivery.copied || !delivery.needsOffer
            }
            let item = NSPasteboardItem()
            guard item.setData(png, forType: .png) else { throw CaptureFailure.encoding }
            // PNG is available immediately. Older clients can ask for TIFF on demand.
            item.setDataProvider(TIFFProvider(png: png), forTypes: [.tiff])
            guard pasteboard.changeCount == original else {
                onFeedback?("剪贴板已有新内容，未覆盖。")
                return false
            }
            pasteboard.clearContents()
            guard pasteboard.writeObjects([item]) else {
                onFeedback?("无法写入剪贴板。")
                return false
            }
            if showSuccess { presentOffer(rect, point: point, image: .init(png: png), copied: true, pin: nil) }
            return true
        } catch {
            guard !Task.isCancelled, generation == version else { return false }
            onFeedback?(window == nil ? "截屏失败，请检查录屏权限或重新框选。" : "窗口已变化或不可用，请重新选择。")
            return false
        }
    }

    func basketAction(for image: ScreenshotPins.OfferedImage) -> (() -> Void)? {
        guard onAddToBasket != nil else { return nil }
        return { [weak self] in
            guard let data = image.png else { return }
            self?.onAddToBasket?(data, image.id)
        }
    }

    func recordingAction(for rect: CGRect, at point: CGPoint?) -> (() -> Void)? {
        guard #available(macOS 15, *), point != nil, recordable(rect), !isRecording else { return nil }
        return { [weak self] in self?.startRecording(rect) }
    }

    func offerReviewedScreenshot(_ image: ScreenshotPins.OfferedImage, copied: Bool,
                                 batch: ScreenshotBatchAction?) -> Bool {
        guard !isPresented, !isRecording, !offer.isPresented, let add = basketAction(for: image),
              let end = CGEvent(source: nil)?.location else { return false }
        return offer.show(area: CGRect(origin: end, size: .zero).insetBy(dx: -24, dy: -24),
                          endPoint: end, status: copied ? "已复制并存档" : "已存档，未复制",
                          add: add, batch: batch)
    }

    private func presentOffer(_ rect: CGRect, point: CGPoint?, image: ScreenshotPins.OfferedImage,
                              copied: Bool, pin: (() -> Void)?, batch: ScreenshotBatchAction? = nil) {
        let record = recordingAction(for: rect, at: point)
        let add = basketAction(for: image)
        let end = point ?? CGEvent(source: nil)?.location ?? rect.origin
        let shown = offer.show(area: rect, endPoint: end, status: copied ? "已复制" : "未复制",
                               record: record, add: add, pin: pin, batch: batch)
        if !shown && copied { onFeedback?("截图已复制，可右键粘贴。") }
    }

    private enum CaptureFailure: Error { case invalidArea, encoding }

    private nonisolated static func capturePNG(in area: CGRect, excluding ids: Set<CGWindowID>,
                                               displayID: CGDirectDisplayID?, window: CaptureWindow?) async throws -> Data {
        let image = try await captureImage(in: area, excluding: ids, displayID: displayID, window: window)
        try Task.checkCancellation()
        return try encodePNG(image)
    }

    /// Only the hit browser window contributes pixels. This path never writes
    /// to the screenshot archive, clipboard, or desktop pins.
    nonisolated static func browserImage(in area: CGRect, window: CaptureWindow) async throws -> Data {
        let image = try await captureImage(in: area, excluding: [], displayID: nil, onlyWindow: window)
        try Task.checkCancellation()
        return try encodePNG(image)
    }

    /// Keep the temporary page sample in memory. Only a bounded thumbnail
    /// containing the original press may leave the capture path.
    nonisolated static func browserThumbnail(in area: CGRect, window: CaptureWindow, at point: CGPoint) async throws -> Data? {
        let image = try await captureImage(in: area, excluding: [], displayID: nil, onlyWindow: window)
        try Task.checkCancellation()
        return try thumbnailPNG(in: image, area: area, at: point)
    }

    nonisolated static func thumbnailPNG(in image: CGImage, area: CGRect, at point: CGPoint) throws -> Data? {
        guard area.contains(point), !area.isEmpty else { return nil }
        let pixel = CGPoint(x: (point.x - area.minX) * CGFloat(image.width) / area.width,
                            y: (point.y - area.minY) * CGFloat(image.height) / area.height)
        guard let bounds = BrowserThumbnail.bounds(in: image, at: pixel), bounds.contains(pixel),
              let cropped = image.cropping(to: bounds) else { return nil }
        return try encodePNG(cropped)
    }

    /// For a snapped window, capture only that window, including any portion
    /// covered by another app. Never fall back to unrelated screen pixels.
    private nonisolated static func captureImage(in area: CGRect, excluding ids: Set<CGWindowID>,
                                                displayID: CGDirectDisplayID?, window: CaptureWindow? = nil,
                                                onlyWindow: CaptureWindow? = nil) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        if let window {
            guard let target = content.windows.first(where: {
                $0.windowID == window.id && $0.owningApplication?.processID == window.pid &&
                $0.isOnScreen && $0.frame.integral == area
            }) else { throw CaptureFailure.invalidArea }
            let filter = SCContentFilter(desktopIndependentWindow: target)
            let scale = max(1, CGFloat(filter.pointPixelScale))
            let config = SCStreamConfiguration()
            let width = (target.frame.width * scale).rounded()
            let height = (target.frame.height * scale).rounded()
            guard width * height <= 100_000_000, width >= 2, height >= 2 else {
                throw CaptureFailure.invalidArea
            }
            config.width = Int(width)
            config.height = Int(height)
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }

        // On mixed-density displays use the highest backing scale for a region.
        let excluded = content.windows.filter { ids.contains($0.windowID) }
        // Image translation must never fall back to the desktop when the
        // source window has moved, closed or ceased being shareable.
        let isolated: SCWindow?
        if let onlyWindow {
            guard let target = content.windows.first(where: {
                $0.windowID == onlyWindow.id && $0.owningApplication?.processID == onlyWindow.pid &&
                $0.isOnScreen && $0.frame.integral == onlyWindow.frame.integral && $0.frame.contains(area)
            }) else { throw CaptureFailure.invalidArea }
            isolated = target
        } else { isolated = nil }
        let parts = content.displays.compactMap { display -> (SCContentFilter, CGRect, CGRect)? in
            let frame = CGDisplayBounds(display.displayID)
            // A changed display layout must not redirect a full-screen capture.
            if let displayID, display.displayID != displayID || frame != area { return nil }
            let region = frame.intersection(area)
            guard !region.isEmpty else { return nil }
            let filter = isolated.map { SCContentFilter(display: display, including: [$0]) }
                ?? SCContentFilter(display: display, excludingWindows: excluded)
            return (filter, region, region.offsetBy(dx: -frame.minX, dy: -frame.minY))
        }
        guard !parts.isEmpty else { throw CaptureFailure.invalidArea }
        let scale = max(1, parts.map { CGFloat($0.0.pointPixelScale) }.max() ?? 1)
        let width = (area.width * scale).rounded()
        let height = (area.height * scale).rounded()
        guard width * height <= 100_000_000, width >= 2, height >= 2 else {
            throw CaptureFailure.invalidArea
        }
        var composite: CGContext?
        if parts.count > 1 || parts[0].1 != area {
            guard let rgb = CGColorSpace(name: CGColorSpace.sRGB),
                  let surface = CGContext(data: nil, width: Int(width), height: Int(height),
                                          bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw CaptureFailure.encoding
            }
            surface.clear(CGRect(x: 0, y: 0, width: width, height: height))
            composite = surface
        }
        for (filter, region, local) in parts {
            try Task.checkCancellation()
            let configuration = SCStreamConfiguration()
            configuration.sourceRect = local
            configuration.width = Int((region.width * scale).rounded())
            configuration.height = Int((region.height * scale).rounded())
            configuration.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            try Task.checkCancellation()
            guard let composite else { return image }
            let destination = CGRect(x: (region.minX - area.minX) * scale,
                                     y: (area.maxY - region.maxY) * scale,
                                     width: region.width * scale, height: region.height * scale)
            composite.draw(image, in: destination)
        }
        guard let image = composite?.makeImage() else { throw CaptureFailure.encoding }
        return image
    }

    nonisolated static func encodePNG(_ image: CGImage) throws -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { throw CaptureFailure.encoding }
        // Avoid trying all five PNG filters on every scanline of a large Retina capture.
        let properties = [kCGImagePropertyPNGDictionary: [
            kCGImagePropertyPNGCompressionFilter: IMAGEIO_PNG_FILTER_SUB
        ]] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { throw CaptureFailure.encoding }
        return output as Data
    }
}

private final class TIFFProvider: NSObject, NSPasteboardItemDataProvider {
    private let png: Data

    init(png: Data) {
        self.png = png
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff,
              let tiff = NSBitmapImageRep(data: png)?.tiffRepresentation else { return }
        item.setData(tiff, forType: .tiff)
    }
}

/// One transparent, mouse-ignoring window per display. Each view draws the
/// same global rectangle, clipped locally, without a border at the screen seam.
private final class SelectionPanel: NSPanel {
    let overlay: SelectionView
    weak var owner: RegionCapture?
    override var canBecomeKey: Bool { !ignoresMouseEvents }
    override var canBecomeMain: Bool { false }

    init(display: CGRect, primaryHeight: CGFloat) {
        let cgFrame = CGRect(x: display.minX, y: primaryHeight - display.maxY,
                             width: display.width, height: display.height)
        overlay = SelectionView(display: cgFrame)
        super.init(contentRect: display, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        isOpaque = false
        backgroundColor = .clear
        level = .popUpMenu
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        contentView = overlay
        setFrame(display, display: false)
    }
}

private enum SelectionInput { case mouse, trackpad, primary }

private enum SelectionStyle: Equatable {
    case normal, gesture(SelectionInput, immediate: Bool), translation, fallbackTranslation, ocr, recording

    var highlighted: Bool {
        switch self {
        case .normal, .gesture: false
        default: true
        }
    }
}

private final class SelectionView: NSView {
    private var style: SelectionStyle = .normal
    private var wholeWindow = false
    private var waitingForWindow = false
    private let display: CGRect
    private var selection: CGRect = .zero
    private var tip: CGPoint?
    override var isFlipped: Bool { true }

    init(display: CGRect) {
        self.display = display
        super.init(frame: CGRect(origin: .zero, size: display.size))
    }

    required init?(coder: NSCoder) { nil }

    private var owner: RegionCapture? { (window as? SelectionPanel)?.owner }
    private func globalPoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x + display.minX, y: p.y + display.minY)
    }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { owner?.startOver(at: globalPoint(event)) }
    override func mouseDragged(with event: NSEvent) { owner?.update(to: globalPoint(event)) }
    override func mouseMoved(with event: NSEvent) { owner?.update(to: globalPoint(event)) }
    override func mouseUp(with event: NSEvent) { owner?.finish(at: globalPoint(event)) }
    override func rightMouseDown(with event: NSEvent) { owner?.cancel() }

    func update(rect: CGRect, pointer: CGPoint?, style: SelectionStyle = .normal,
                window: Bool = false, waiting: Bool = false) {
        let next = rect.offsetBy(dx: -display.minX, dy: -display.minY)
        let cursor = pointer.flatMap { p in
            display.contains(p) ? CGPoint(x: p.x - display.minX, y: p.y - display.minY) : nil
        }
        guard selection != next || tip != cursor || style != self.style ||
              wholeWindow != window || waitingForWindow != waiting else { return }
        self.style = style
        wholeWindow = window
        waitingForWindow = waiting
        if cursor == nil, tip == nil, !selection.intersects(bounds), !next.intersects(bounds) { return }
        selection = next
        tip = cursor
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.cgContext.clear(dirtyRect)
        let mask = NSBezierPath(rect: bounds)
        let hole = selection.intersection(bounds)
        if !hole.isEmpty { mask.appendRect(hole) }
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.32).setFill()
        mask.fill()
        let accent: NSColor = style == .recording ? .systemRed : .systemBlue
        if !selection.isEmpty {
            let radius: CGFloat = wholeWindow ? 11 : 0
            let edge = NSBezierPath(roundedRect: selection.insetBy(dx: 0.5, dy: 0.5),
                                    xRadius: radius, yRadius: radius)
            if wholeWindow {
                accent.withAlphaComponent(0.12).setFill()
                edge.fill()
                accent.withAlphaComponent(0.3).setStroke()
                edge.lineWidth = 8
                edge.stroke()
            }
            NSColor.black.withAlphaComponent(0.55).setStroke()
            edge.lineWidth = wholeWindow ? 4 : 2
            edge.stroke()
            let highlighted = wholeWindow || style.highlighted
            (highlighted ? accent : .white).setStroke()
            edge.lineWidth = highlighted ? 2 : 1
            edge.stroke()
        }
        guard let tip else { return }
        let guide = NSBezierPath()
        for sign: CGFloat in [-1, 1] {
            guide.move(to: CGPoint(x: tip.x + 3 * sign, y: tip.y))
            guide.line(to: CGPoint(x: tip.x + 12 * sign, y: tip.y))
            guide.move(to: CGPoint(x: tip.x, y: tip.y + 3 * sign))
            guide.line(to: CGPoint(x: tip.x, y: tip.y + 12 * sign))
        }
        NSColor.black.withAlphaComponent(0.75).setStroke()
        guide.lineWidth = 3
        guide.stroke()
        NSColor.white.setStroke()
        guide.lineWidth = 1.5
        guide.stroke()
        let sizeText = "\(Int(selection.width)) × \(Int(selection.height))"
        let hint = wholeWindow ? "已选窗口，继续拖动解除" : (waitingForWindow ? "停留选窗口" : sizeText)
        let message: String
        switch style {
        case .ocr:
            message = selection.isEmpty ? "拖动框选要识别的文字" : "框选识字   ·   \(sizeText)"
        case .translation, .fallbackTranslation:
            let prompt = style == .fallbackTranslation ? "未识别到所选内容，请拖动框选翻译" : "拖动框选要翻译的文字"
            message = selection.isEmpty ? prompt : "框选翻译   ·   \(sizeText)"
        case .gesture(let input, let immediate):
            if selection.isEmpty {
                message = input == .trackpad ? "拖动框选，或松开后用单指框选" : "拖动框选区域"
            } else {
                let release = immediate ? "松开截图" : "松开后确认"
                let alternate = input == .mouse ? "   ·   中键切换录屏" : ""
                message = "\(release)   ·   \(hint)\(alternate)"
            }
        case .recording:
            message = "松开录制   ·   \(hint)   ·   中键切回截图"
        case .normal:
            message = selection.isEmpty ? "拖动框选区域" : "\(sizeText) 点"
        }
        let label = NSAttributedString(string: message, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white
        ])
        let size = label.size()
        let w = ceil(size.width) + 18, h = ceil(size.height) + 10
        let x = tip.x + w + 18 < bounds.width ? tip.x + 14 : max(4, tip.x - w - 14)
        let y = tip.y + h + 18 < bounds.height ? tip.y + 14 : max(4, tip.y - h - 14)
        let badge = NSRect(x: x, y: y, width: w, height: h)
        let color: NSColor = style == .recording
            ? NSColor(srgbRed: 0.68, green: 0.08, blue: 0.08, alpha: 1)
            : (wholeWindow ? NSColor(srgbRed: 0.02, green: 0.31, blue: 0.70, alpha: 1) : .black)
        color.withAlphaComponent(0.87).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 7, yRadius: 7).fill()
        label.draw(at: CGPoint(x: x + 9, y: y + 5))
    }
}

private final class CaptureActionPanel: NSPanel {
    private let model = CaptureHint()
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(area: CGRect, endPoint: CGPoint, recording: Bool, owner: RegionCapture) {
        let height = NSScreen.screens.first?.frame.height ?? 0
        let end = CGPoint(x: endPoint.x, y: height - endPoint.y)
        let screen = NSScreen.screens.first { $0.frame.contains(end) } ?? NSScreen.main
        let visible = screen?.visibleFrame.insetBy(dx: 10, dy: 10) ?? .zero
        let size = CGSize(width: 372, height: 88)
        let x = min(max(area.midX - size.width/2, visible.minX), visible.maxX - size.width)
        let below = height - area.maxY - size.height - 5
        let above = height - area.minY + 5
        let y = below >= visible.minY ? below : min(above, visible.maxY - size.height)
        let frame = CGRect(origin: CGPoint(x: x, y: max(visible.minY, min(y, visible.maxY-size.height))), size: size)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .init(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        contentView = NSHostingView(rootView: SelectionActions(
            area: area, recording: recording, hint: model,
            cancel: { [weak owner] in owner?.cancel() },
            confirm: { [weak owner] in owner?.confirm(record: $0) }
        ))
        setFrame(frame, display: false)
    }

    func showWarning() { model.warning = true }
}

private final class CaptureHint: ObservableObject {
    @Published var warning = false
}

private struct SelectionActions: View {
    let area: CGRect
    let recording: Bool
    @ObservedObject var hint: CaptureHint
    let cancel: () -> Void
    let confirm: (Bool) -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button(action: cancel) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .frame(width: 24)
                    .help("取消")
                Divider().frame(height: 18)
                if recording {
                    copyButton.buttonStyle(.bordered)
                    videoButton.buttonStyle(.borderedProminent).tint(.red)
                } else {
                    videoButton.buttonStyle(.bordered)
                    copyButton.buttonStyle(.borderedProminent).tint(.accentColor)
                }
            }
            .controlSize(.large)
            if hint.warning {
                Text("请在同一块屏幕内重新框选至少 16 × 16 点的区域。")
                    .foregroundStyle(.red)
            } else {
                Text("\(Int(area.width)) × \(Int(area.height)) 点   ·   拖动可重新框选   ·   右击取消")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .frame(width: 352, height: 78)
        .macMouseMaterial()
        .padding(5)
    }

    private var copyButton: some View {
        Button("截取选区", systemImage: "camera.viewfinder") { confirm(false) }.help("截取选区")
    }
    private var videoButton: some View {
        Button("录制选区", systemImage: "record.circle") { confirm(true) }
            .help("开始静音录屏，可在浮动工具栏暂停、继续或停止")
    }
}
