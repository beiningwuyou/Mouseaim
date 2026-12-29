import AppKit
import SwiftUI

enum PinZoomCommand: Equatable, Sendable {
    case zoomIn, zoomOut, reset
    case magnify(CGFloat)
}

/// AppKit routes the initial click to the topmost canvas. Keep that target and
/// the original anchor even when the pointer moves over another pin in the menu.
@MainActor
final class PinZoomMenu: NSMenu {
    private var performZoom: ((PinZoomCommand) -> Void)?

    convenience init(performZoom: @escaping (PinZoomCommand) -> Void) {
        self.init(title: "缩放贴图")
        self.performZoom = performZoom
        let options: [(String, String, PinZoomCommand)] = [
            ("放大", "plus.magnifyingglass", .zoomIn),
            ("缩小", "minus.magnifyingglass", .zoomOut),
            ("恢复原始大小", "1.magnifyingglass", .reset)
        ]
        for (title, symbol, command) in options {
            let item = addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = command
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        }
    }

    @objc private func choose(_ item: NSMenuItem) {
        if let command = item.representedObject as? PinZoomCommand { performZoom?(command) }
    }
}

/// Compute window geometry only. The editor and exported image stay at full resolution.
struct PinImageLayout {
    let pixels: CGSize
    let visibleFrame: CGRect
    let backingScale: CGFloat
    private var longEdge: CGFloat { max(pixels.width, pixels.height) }
    private var originalScale: CGFloat { 1 / backingScale }
    private var bounds: CGRect { visibleFrame.insetBy(dx: 8, dy: 8) }

    var initialScale: CGFloat {
        // Small pins start large enough to grab. Reset can still show their actual pixels.
        max(100 / longEdge, min(originalScale, visibleFrame.width * 0.65 / pixels.width,
                                visibleFrame.height * 0.68 / pixels.height))
    }

    // A thin image may have its short edge rounded up to a single point.
    func scale(for displayed: CGSize) -> CGFloat {
        max(displayed.width, displayed.height) / longEdge
    }

    func frame(at point: CGPoint, scale: CGFloat, anchor: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> CGRect {
        // Leave room for the editor above or below the image, even when zoomed in.
        let maximum = min(bounds.width / pixels.width, max(1, bounds.height - 116) / pixels.height)
        let minimum = min(100 / longEdge, originalScale / 4)
        let s = min(maximum, max(minimum, scale))
        // Odd-sized Retina images need half-point dimensions for pixel-for-pixel display.
        func aligned(_ value: CGFloat) -> CGFloat { (value * backingScale).rounded() / backingScale }
        let width = max(1, aligned(pixels.width * s))
        let height = max(1, aligned(pixels.height * s))
        let x = max(bounds.minX, min(point.x - width * anchor.x, bounds.maxX - width))
        let y = max(bounds.minY, min(point.y - height * anchor.y, bounds.maxY - height))
        return CGRect(x: aligned(x), y: aligned(y), width: width, height: height)
    }

    func zoom(_ command: PinZoomCommand, from current: CGRect, at point: CGPoint) -> CGRect {
        // Use the long edge so rounding a very narrow image to one point doesn't stall zoom.
        let length = max(current.width, current.height)
        let next: CGFloat
        switch command {
        case .zoomIn: next = max(length * 1.25, length + 1) / longEdge
        case .zoomOut: next = min(length / 1.25, length - 1) / longEdge
        case .reset: next = originalScale
        case .magnify(let factor):
            guard factor.isFinite, factor > 0 else { return current }
            next = length * factor / longEdge
        }
        // Keep the same part of the image under the pointer during repeated zooms.
        let anchor = CGPoint(x: (point.x - current.minX) / current.width, y: (point.y - current.minY) / current.height)
        var result = frame(at: point, scale: next, anchor: anchor)
        // Rounding must not expose a different pin beneath the last pixel.
        if bounds.contains(point) {
            if point.x >= result.maxX { result.origin.x += originalScale }
            if point.y >= result.maxY { result.origin.y += originalScale }
            if point.x < result.minX { result.origin.x -= originalScale }
            if point.y < result.minY { result.origin.y -= originalScale }
        }
        return result
    }
}

@MainActor
final class PinnedImageController {
    private var document: PinEditorDocument
    private var panel: PinPanel?
    private var toolbar: PinPanel?
    private var textInput: PinTextInput?
    private let canvas = PinCanvas()
    private let notice = QuickToolNotice()
    private var tool: PinEditorTool?
    private var visible = false
    private let onChange: (CGImage) -> Void
    private let onCopy: () -> Void
    private let onShare: (NSView) -> Void
    private let onSelect: () -> Void
    private let onClose: () -> Void
    var onBeginEditing: (() -> Void)?
    var onFinishEditing: (() -> Void)?
    var onDone: (() -> Void)?
    private(set) var isEditing = false
    private(set) var isDraft: Bool
    private(set) var isSaving = false
    private var confirmingDiscard = false
    private var localMonitor: Any?
    private var globalMonitor: Any?

    init(image: CGImage, draft: Bool = false, onChange: @escaping (CGImage) -> Void, onCopy: @escaping () -> Void,
         onShare: @escaping (NSView) -> Void, onSelect: @escaping () -> Void, onClose: @escaping () -> Void) {
        isDraft = draft
        document = PinEditorDocument(image: image)
        self.onChange = onChange
        self.onCopy = onCopy
        self.onShare = onShare
        self.onSelect = onSelect
        self.onClose = onClose
        canvas.owner = self
        canvas.setImage(image)
    }

    var image: CGImage { document.image }

    var imageWindow: (number: Int, frame: CGRect)? {
        guard let panel, panel.isVisible, panel.windowNumber > 0 else { return nil }
        return (panel.windowNumber, panel.frame)
    }

    var hasPendingText: Bool { textInput != nil }
    fileprivate var canZoom: Bool {
        visible && !isSaving && !confirmingDiscard && !hasPendingText && !canvas.isTrackingGesture
    }

    var windowIDs: Set<CGWindowID> {
        Set([panel, toolbar, textInput].compactMap { window in
            guard let window, window.isVisible, window.windowNumber > 0 else { return nil }
            return CGWindowID(window.windowNumber)
        })
    }

    func contains(_ point: CGPoint) -> Bool {
        [panel, toolbar, textInput].contains { window in
            guard let window else { return false }
            return window.isVisible && window.frame.contains(point)
        }
    }

    private func screen(at point: CGPoint) -> NSScreen? {
        NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? panel?.screen ?? NSScreen.main
    }

    func show(at point: CGPoint, editing: Bool, visible: Bool = true) {
        guard let screen = screen(at: point) else { return }
        if panel == nil {
            let pin = PinPanel(title: "桌面贴图")
            pin.contentView = canvas
            panel = pin
        }
        place(center: point, scale: layout(on: screen).initialScale, screen: screen)
        if visible { reveal() }
        // The capture callback may create a draft just before the selection overlay
        // goes away. Prepare the toolbar now, but keep both panels off screen.
        if editing { beginEditing() }
    }

    func edit() {
        reveal()
        beginEditing()
    }

    private func beginEditing() {
        guard !isEditing else { return }
        isEditing = true
        onBeginEditing?()
        updateControls()
        watchOutsideClicks()
    }

    // Nonactivating panels do not necessarily resign key when another app gets a click.
    // Watch only while the bar is visible, and leave its menus and popovers alone.
    private func watchOutsideClicks() {
        guard visible, isEditing, panel != nil, localMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let window = event.window,
                      window !== self.panel, window !== self.toolbar, window !== self.textInput,
                      window.level.rawValue <= NSWindow.Level.floating.rawValue,
                      window.parent !== self.toolbar else { return }
                self.dismissControlsForOutsideClick()
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismissControlsForOutsideClick() }
        }
    }

    func dismissControlsForOutsideClick() {
        guard isEditing, commitText() else { return }
        // Keep private drafts on the desktop. Never copy or archive on a background click.
        finishEditing()
    }

    private func stopWatchingClicks() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
    }

    func finishEditing() {
        guard isEditing else { return }
        stopWatchingClicks()
        cancelText()
        isEditing = false
        confirmingDiscard = false
        tool = nil
        updateControls()
        onFinishEditing?()
    }

    func hide() {
        stopWatchingClicks()
        visible = false
        cancelText()
        notice.hide()
        canvas.cancelGesture()
        toolbar?.orderOut(nil)
        panel?.orderOut(nil)
    }

    func reveal() {
        visible = true
        panel?.orderFrontRegardless()
        if isEditing { toolbar?.orderFrontRegardless(); watchOutsideClicks() }
    }

    func close() {
        hide()
        toolbar?.contentView = nil
        toolbar = nil
        panel?.contentView = nil
        panel = nil
        isEditing = false
        confirmingDiscard = false
        tool = nil
    }

    isolated deinit { close() }

    @discardableResult
    func apply(_ tool: PinEditorTool, from: CGPoint, to: CGPoint) -> Bool {
        commit(PinEdit(tool, from: from, to: to, image: image))
    }

    private func commit(_ operation: PinEdit?) -> Bool {
        guard !isSaving else { return false }
        let previous = image
        guard document.apply(operation) else { return false }
        if operation?.tool == .crop { self.tool = nil }
        changed(from: previous)
        return true
    }

    fileprivate func commitStroke(_ tool: PinEditorTool, from: CGPoint, to: CGPoint, points: [CGPoint]) {
        if !commit(PinEdit(tool, from: from, to: to, image: image, points: points)) {
            notice.show("未能应用“\(tool.title)”，请重新框选。")
        }
    }

    fileprivate func startText(at point: CGPoint, screenPoint: CGPoint) {
        guard !isSaving, let screen = screen(at: screenPoint), commitText() else { return }
        let input = PinTextInput(anchor: point)
        input.preview = { [weak self] text in
            guard let self else { return }
            self.canvas.previewText(text, at: point, image: self.image)
        }
        input.confirm = { [weak self] in _ = self?.commitText() }
        input.cancel = { [weak self] in self?.cancelText() }
        textInput = input
        input.present(at: screenPoint, in: screen.visibleFrame)
    }

    private func cancelText() {
        textInput?.orderOut(nil)
        textInput = nil
        canvas.cancelGesture()
    }

    private func commitText() -> Bool {
        guard let input = textInput else { return true }
        let value = input.value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty {
            let operation = PinEdit(.text, from: input.anchor, to: input.anchor, image: image, text: value)
            guard commit(operation) else {
                notice.show("未能添加文字，请缩短标注后重试。")
                return false
            }
        }
        cancelText()
        return true
    }

    func beginDraftSave() -> Bool {
        guard isDraft, !isSaving, commitText() else { return false }
        isSaving = true
        confirmingDiscard = false
        canvas.cancelGesture()
        updateControls()
        return true
    }

    func endDraftSave(saved: Bool) {
        isSaving = false
        if saved { isDraft = false }
        confirmingDiscard = false
        updateControls()
    }

    func perform(_ action: PinEditorAction) {
        guard !isSaving else { return }
        // Confirm on the existing nonactivating toolbar. Keep any pending text
        // until the user chooses to discard the image.
        switch action {
        case .close where isDraft:
            confirmingDiscard = true
            if isEditing { updateControls() } else { edit() }
            return
        case .discard:
            guard isDraft, confirmingDiscard else { return }
            cancelText()
            onClose()
            return
        case .keepEditing:
            confirmingDiscard = false
            updateControls()
            return
        default:
            guard !confirmingDiscard else { return }
        }
        if textInput != nil {
            switch action {
            case .undo, .redo: cancelText(); return
            case .close: cancelText()
            default: guard commitText() else { return }
            }
        }
        switch action {
        case .choose(let choice):
            tool = tool == choice ? nil : choice
            updateControls()
        case .undo, .redo:
            let previous = image
            let changedImage: Bool
            if case .undo = action { changedImage = document.undo() }
            else { changedImage = document.redo() }
            if changedImage { changed(from: previous) }
        case .select: onSelect()
        case .copy: onCopy()
        case .share:
            if let anchor = toolbar?.contentView { onShare(anchor) }
        case .done:
            guard isEditing else { return }
            onDone?()
            if !isDraft { finishEditing() }
        case .close: onClose()
        case .keepEditing, .discard: break
        }
    }

    private func changed(from previous: CGImage) {
        canvas.setImage(image)
        if let panel, let screen = panel.screen,
           previous.width != image.width || previous.height != image.height {
            let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
            place(center: center, scale: panel.frame.width / CGFloat(previous.width), screen: screen)
        }
        updateControls()
        onChange(image)
    }

    private func updateControls() {
        canvas.configure(editing: isEditing && !isSaving, tool: isSaving ? nil : tool)
        guard isEditing else {
            toolbar?.orderOut(nil)
            toolbar = nil
            return
        }
        guard let panel else { return }
        let host: PinBarHost
        var bar = PinEditorBar(tool: tool, canUndo: document.canUndo, canRedo: document.canRedo,
                               isDraft: isDraft, isSaving: isSaving, confirmingDiscard: confirmingDiscard,
                               action: { [weak self] in self?.perform($0) },
                               move: { [weak self] in self?.move(by: $0) })
        if let view = toolbar?.contentView as? PinBarHost {
            host = view
            host.rootView = bar
        } else {
            let controls = PinPanel(title: "编辑贴图")
            host = PinBarHost(rootView: bar)
            controls.contentView = host
            toolbar = controls
        }
        if let screen = panel.screen, host.fittingSize.width > screen.visibleFrame.width - 16 {
            bar.compact = true
            host.rootView = bar
        }
        toolbar?.setContentSize(host.fittingSize)
        positionBar()
        if visible { toolbar?.presentPalette() }
    }

    private func positionBar() {
        guard let toolbar, let panel, let screen = panel.screen else { return }
        let frame = panel.frame
        let bounds = screen.visibleFrame.insetBy(dx: 5, dy: 5)
        let size = toolbar.frame.size
        let x = max(bounds.minX, min(frame.midX - size.width / 2, bounds.maxX - size.width))
        let above = frame.maxY + 3
        let y = above + size.height <= bounds.maxY ? above : frame.minY - size.height - 3
        toolbar.setFrameOrigin(CGPoint(x: x.rounded(), y: max(bounds.minY, y.rounded())))
    }

    private func layout(on screen: NSScreen) -> PinImageLayout {
        PinImageLayout(pixels: CGSize(width: image.width, height: image.height),
                       visibleFrame: screen.visibleFrame, backingScale: screen.backingScaleFactor)
    }

    private func place(center: CGPoint, scale: CGFloat, screen: NSScreen) {
        guard let panel else { return }
        panel.setFrame(layout(on: screen).frame(at: center, scale: scale), display: true)
        positionBar()
    }

    @discardableResult
    func zoom(_ command: PinZoomCommand, at point: CGPoint) -> Bool {
        guard canZoom, let panel, panel.isVisible, panel.frame.contains(point), let screen = panel.screen else { return false }
        let next = layout(on: screen).zoom(command, from: panel.frame, at: point)
        if next != panel.frame {
            panel.setFrame(next, display: true)
            positionBar()
        }
        return true
    }

    fileprivate func move(by delta: CGPoint) {
        guard let panel else { return }
        let center = CGPoint(x: panel.frame.midX + delta.x, y: panel.frame.midY + delta.y)
        guard let screen = screen(at: NSEvent.mouseLocation) ?? screen(at: center) else { return }
        place(center: center, scale: layout(on: screen).scale(for: panel.frame.size), screen: screen)
    }
}

private class PinPanel: NSPanel {
    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }

    init(title: String) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        self.title = title
        isOpaque = false
        backgroundColor = .clear
        isReleasedWhenClosed = false
        isRestorable = false
        isFloatingPanel = true
        hidesOnDeactivate = false
        hasShadow = true
        animationBehavior = .none
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
    }
}

/// Only the field accepts key focus. A pin and its toolbar remain nonactivating.
private final class PinTextInput: PinPanel, NSTextFieldDelegate {
    override var canBecomeKey: Bool { true }
    let anchor: CGPoint
    private let field = NSTextField()
    var preview: ((String) -> Void)?
    var confirm: (() -> Void)?
    var cancel: (() -> Void)?
    var value: String { field.currentEditor()?.string ?? field.stringValue }

    init(anchor: CGPoint) {
        self.anchor = anchor
        super.init(title: "添加文字")
        let surface = NSVisualEffectView(frame: CGRect(x: 0, y: 0, width: 314, height: 46))
        surface.material = .popover
        surface.state = .active
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 15
        surface.layer?.masksToBounds = true
        field.placeholderString = "输入标注文字"
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.bezelStyle = .roundedBezel
        field.delegate = self
        field.target = self
        field.action = #selector(add)
        field.cell?.sendsActionOnEndEditing = false
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "取消")!,
                             target: self, action: #selector(cancelEntry))
        close.isBordered = false
        close.toolTip = "取消"
        let add = NSButton(title: "添加", target: self, action: #selector(add))
        add.bezelStyle = .rounded
        let row = NSStackView(views: [close, field, add])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.spacing = 8
        row.alignment = .centerY
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        surface.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -12),
            row.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            field.widthAnchor.constraint(greaterThanOrEqualToConstant: 184)
        ])
        setContentSize(surface.frame.size)
        contentView = surface
    }

    func present(at point: CGPoint, in bounds: CGRect) {
        let size = frame.size
        let x = max(bounds.minX, min(point.x - 32, bounds.maxX - size.width))
        let below = point.y - size.height - 32
        let y = below >= bounds.minY ? below : point.y + 8
        setFrameOrigin(CGPoint(x: x, y: min(y, bounds.maxY - size.height)))
        makeKeyAndOrderFront(nil)
        makeFirstResponder(field)
    }

    func controlTextDidChange(_ obj: Notification) { preview?(value) }

    @objc private func add() { confirm?() }
    @objc private func cancelEntry() { cancel?() }
}

private final class PinBarHost: NSHostingView<PinEditorBar> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
private final class PinCanvas: NSView {
    weak var owner: PinnedImageController?
    private var displayed: NSImage?
    private var tool: PinEditorTool?
    private var editing = false
    private var start: CGPoint?
    var isTrackingGesture: Bool { start != nil }
    private var lastScreenPoint: CGPoint?
    private var dragged = false
    private var preview: PinEdit?
    private var points: [CGPoint] = []
    private var tracking: NSTrackingArea?
    private lazy var closeButton = corner("xmark", "关闭贴图", #selector(closePin))
    private lazy var selectButton = corner("checkmark.circle", "多选", #selector(selectPin))

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setImage(_ image: CGImage) {
        displayed = NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
        needsDisplay = true
    }

    func configure(editing: Bool, tool: PinEditorTool?) {
        self.editing = editing
        self.tool = tool
        cancelGesture()
        window?.invalidateCursorRects(for: self)
        showButtons(false)
    }

    func previewText(_ text: String, at point: CGPoint, image: CGImage) {
        preview = PinEdit(.text, from: point, to: point, image: image, text: text)
        needsDisplay = true
    }

    func cancelGesture() {
        points.removeAll()
        start = nil
        lastScreenPoint = nil
        dragged = false
        preview = nil
        needsDisplay = true
    }

    private func corner(_ symbol: String, _ title: String, _ action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: title)!,
                              target: self, action: action)
        button.isBordered = false
        button.toolTip = title
        button.isHidden = true
        button.wantsLayer = true
        button.layer?.cornerRadius = 12
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
        button.contentTintColor = .labelColor
        addSubview(button)
        return button
    }

    @objc private func closePin() { owner?.perform(.close) }
    @objc private func selectPin() { owner?.perform(.select) }

    private func showButtons(_ show: Bool) {
        let hidden = !show || editing || dragged || bounds.width < 72 || bounds.height < 38
        closeButton.frame = CGRect(x: bounds.width - 30, y: 6, width: 24, height: 24)
        selectButton.frame = CGRect(x: 6, y: 6, width: 24, height: 24)
        for button in [selectButton, closeButton] {
            button.isHidden = hidden
            button.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
        if let window {
            showButtons(bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
        }
    }

    override func mouseEntered(with event: NSEvent) { showButtons(true) }
    override func mouseExited(with event: NSEvent) { showButtons(false) }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: tool == nil ? .openHand : tool == .text ? .iBeam : .crosshair)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let displayed, let g = NSGraphicsContext.current?.cgContext else { return }
        g.saveGState()
        defer { g.restoreGState() }
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).addClip()
        displayed.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true,
                       hints: [.interpolation: NSImageInterpolation.high.rawValue])
        guard let preview else { return }
        let scale = bounds.width / displayed.size.width
        g.scaleBy(x: scale, y: bounds.height / displayed.size.height)
        switch preview.tool {
        case .arrow, .rectangle, .mask, .pen, .text: preview.drawMark(in: g)
        case .crop, .mosaic:
            let rect = preview.rect
            g.setFillColor(gray: 0, alpha: 0.45)
            if preview.tool == .crop {
                g.addRect(CGRect(origin: .zero, size: displayed.size))
                g.addRect(rect)
                g.fillPath(using: .evenOdd)
                g.setLineWidth(0.75 / scale)
                g.setStrokeColor(gray: 1, alpha: 0.62)
                for division in [1.0 / 3, 2.0 / 3] {
                    let x = rect.minX + rect.width * division, y = rect.minY + rect.height * division
                    g.move(to: CGPoint(x: x, y: rect.minY))
                    g.addLine(to: CGPoint(x: x, y: rect.maxY))
                    g.move(to: CGPoint(x: rect.minX, y: y))
                    g.addLine(to: CGPoint(x: rect.maxX, y: y))
                }
                g.strokePath()
            } else {
                g.fill(rect)
            }
            g.setLineWidth(2.5 / scale)
            g.setStrokeColor(gray: 0, alpha: 0.45)
            g.stroke(rect)
            g.setLineWidth(1.5 / scale)
            g.setStrokeColor(gray: 1, alpha: 1)
            g.stroke(rect)
        }
    }

    private func pixel(_ point: CGPoint) -> CGPoint {
        guard let displayed else { return .zero }
        return CGPoint(x: point.x * displayed.size.width / max(1, bounds.width),
                       y: point.y * displayed.size.height / max(1, bounds.height))
    }

    override func mouseDown(with event: NSEvent) {
        owner?.reveal()
        let point = convert(event.locationInWindow, from: nil)
        start = point
        if tool == .pen { points = [pixel(point)] }
        lastScreenPoint = window?.convertPoint(toScreen: event.locationInWindow)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let owner, let start, let window else { return }
        let here = convert(event.locationInWindow, from: nil)
        guard dragged || hypot(here.x - start.x, here.y - start.y) >= 3 else { return }
        dragged = true
        showButtons(false)
        if let tool {
            if tool == .pen { points.append(pixel(here)) }
            preview = PinEdit(tool, from: pixel(start), to: pixel(here), image: owner.image, points: points)
            needsDisplay = true
        } else if let lastScreenPoint {
            let point = window.convertPoint(toScreen: event.locationInWindow)
            owner.move(by: CGPoint(x: point.x - lastScreenPoint.x, y: point.y - lastScreenPoint.y))
            self.lastScreenPoint = point
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let owner, let start else { return }
        let end = convert(event.locationInWindow, from: nil)
        let moved = dragged || hypot(end.x - start.x, end.y - start.y) >= 3
        let choice = tool
        let path = points
        cancelGesture()
        if choice == .text, let window {
            owner.startText(at: pixel(end), screenPoint: window.convertPoint(toScreen: event.locationInWindow))
        } else if !moved {
            if !editing { owner.edit() }
        } else if let choice {
            owner.commitStroke(choice, from: pixel(start), to: pixel(end), points: choice == .pen ? path + [pixel(end)] : [])
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let owner, owner.canZoom, let window else { return nil }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        return PinZoomMenu { [weak owner] command in
            owner?.zoom(command, at: point)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let window else { return }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.009 : 0.095)
        let point = window.convertPoint(toScreen: event.locationInWindow)
        owner?.zoom(.magnify(exp(max(-0.4, min(0.4, delta)))), at: point)
    }

    override func magnify(with event: NSEvent) {
        guard let window else { return }
        let point = window.convertPoint(toScreen: event.locationInWindow)
        owner?.zoom(.magnify(1 + event.magnification), at: point)
    }
}
