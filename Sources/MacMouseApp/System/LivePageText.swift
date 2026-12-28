import AppKit
import Vision
import VisionKit

/// Only the user's crop enters OCR. Neither the image nor the transcript is saved.
@MainActor
final class LivePageText {
    var onTranslate: ((String, NSPoint) -> Void)?
    var onFeedback: ((String) -> Void)?
    private var panel: PageTextPanel?
    private var task: Task<Void, Never>?
    private var localClick: Any?
    private var outsideClick: Any?
    var isPresented: Bool { panel != nil }

    /// Area uses global CG points, with the origin at the primary display's top left.
    func show(_ image: CGImage, in area: CGRect, on screen: NSScreen) {
        dismiss()
        guard !area.isEmpty, !area.isInfinite, let primary = NSScreen.screens.first else { return }
        let crop = NSRect(x: area.minX, y: primary.frame.maxY - area.maxY, width: area.width, height: area.height)
        let view = PageTextPanel(image: image, crop: crop, screen: screen)
        panel = view
        view.closePage = { [weak self] in self?.dismiss() }
        view.copyText = { [weak self] text in
            guard let self, !text.isEmpty else { return }
            let board = NSPasteboard.general
            board.clearContents()
            guard board.setString(text, forType: .string) else {
                self.onFeedback?("未能复制文字。请重试。")
                return
            }
            self.dismiss()
            self.onFeedback?("文字已复制，按 ⌘V 粘贴。")
        }
        if onTranslate != nil {
            view.translateText = { [weak self] text, point in
                guard let self, !text.isEmpty else { return }
                self.dismiss()
                self.onTranslate?(text, point)
            }
        }
        view.makeKeyAndOrderFront(nil)
        // The result occupies only the selected area and its controls. Let the
        // next click anywhere else close it and reach the underlying application.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClick = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self, weak view] event in
            if let view, self?.panel === view, event.window !== view { self?.dismiss() }
            return event
        }
        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self, weak view] _ in
            if let view, self?.panel === view { self?.dismiss() }
        }
        task = Task { [weak self, weak view] in
            do {
                if let result = try? await Self.analyze(image) {
                    guard !Task.isCancelled, let view, self?.panel === view else { return }
                    view.present(text: result.transcript, analysis: result)
                } else {
                    try Task.checkCancellation()
                    let text = try await Self.recognizeWithVision(image)
                    guard !Task.isCancelled, let view, self?.panel === view else { return }
                    view.present(text: text, analysis: nil)
                }
            } catch {
                guard !Task.isCancelled, let self, self.panel === view else { return }
                self.dismiss()
                self.onFeedback?(error is NoText ? "选区内没有识别到文字，请放大后重新框选。" : "未能识别文字，请重试。")
            }
        }
    }

    func dismiss() {
        task?.cancel()
        task = nil
        if let localClick { NSEvent.removeMonitor(localClick) }
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        localClick = nil
        outsideClick = nil
        panel?.orderOut(nil)
        panel = nil
    }

    isolated deinit { dismiss() }

    // Transfer the new VisionKit result once, to the main-actor overlay.
    private nonisolated static func analyze(_ image: CGImage) async throws -> sending ImageAnalysis? {
        try Task.checkCancellation()
        guard ImageAnalyzer.isSupported else { return nil }
        let analyzer = ImageAnalyzer()
        // Use Live Text's automatic language selection, including mixed scripts.
        let options = ImageAnalyzer.Configuration([.text])
        let result = try await analyzer.analyze(image, orientation: .up, configuration: options)
        try Task.checkCancellation()
        guard result.hasResults(for: .text),
              !result.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return result
    }

    private struct NoText: LocalizedError {
        var errorDescription: String? { "没有识别到文字，请放大文字后重试。" }
    }

    /// Region translations share the same fast OCR path as the page overlay.
    nonisolated static func recognize(_ image: CGImage) async throws -> String {
        if let result = try? await analyze(image) {
            return result.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return try await recognizeWithVision(image)
    }

    private nonisolated static func recognizeWithVision(_ image: CGImage) async throws -> String {
        try Task.checkCancellation()
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        try Task.checkCancellation()
        let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw NoText() }
        return text
    }
}

private final class PageTextPanel: NSPanel, ImageAnalysisOverlayViewDelegate, NSTextViewDelegate {
    var closePage: (() -> Void)?
    var copyText: ((String) -> Void)?
    var translateText: ((String, NSPoint) -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    private let photo = NSImageView()
    private let live = ImageAnalysisOverlayView(frame: .zero)
    private let scroll = NSTextView.scrollableTextView()
    private var reader: NSTextView { scroll.documentView as! NSTextView }
    private let mode = NSSegmentedControl(labels: ["选区", "文本"], trackingMode: .selectOne, target: nil, action: nil)
    private let status = NSTextField(labelWithString: "正在识别文字…")
    private let copySelection = NSButton(title: "复制选中", target: nil, action: nil)
    private let copyAll = NSButton(title: "复制全部", target: nil, action: nil)
    private let translate = NSButton(title: "翻译选中", target: nil, action: nil)
    private let bar: NSView
    private let usable: NSRect
    private let crop: NSRect

    init(image: CGImage, crop: NSRect, screen: NSScreen) {
        self.crop = crop
        usable = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let strip = NSStackView()
        strip.orientation = .horizontal
        strip.alignment = .centerY
        strip.spacing = 9
        strip.edgeInsets = .init(top: 10, left: 14, bottom: 10, right: 14)
        // A frozen page may be pure white, even while the system uses Dark Mode.
        strip.appearance = NSAppearance(named: .darkAqua)
        strip.wantsLayer = true
        strip.layer?.cornerRadius = 20
        strip.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.64).cgColor
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 20
            glass.contentView = strip
            bar = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.state = .active
            effect.blendingMode = .withinWindow
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 18
            effect.layer?.masksToBounds = true
            effect.addSubview(strip)
            strip.autoresizingMask = [.width, .height]
            bar = effect
        }
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "选区取词"
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        isRestorable = false
        isMovable = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let root = NSView()
        contentView = root

        photo.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        photo.imageScaling = .scaleProportionallyUpOrDown
        photo.wantsLayer = true
        photo.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.8).cgColor
        photo.layer?.borderWidth = 1.5
        photo.layer?.cornerRadius = 5
        photo.layer?.masksToBounds = true
        root.addSubview(photo)
        live.delegate = self
        live.trackingImageView = photo
        live.preferredInteractionTypes = .textSelection
        live.isSupplementaryInterfaceHidden = true
        root.addSubview(live)

        scroll.isHidden = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 14
        scroll.layer?.masksToBounds = true
        reader.isEditable = false
        reader.isSelectable = true
        reader.isRichText = false
        reader.textContainerInset = NSSize(width: 20, height: 16)
        reader.font = .systemFont(ofSize: 17)
        reader.delegate = self
        root.addSubview(scroll)

        mode.selectedSegment = 0
        mode.isEnabled = false
        mode.target = self
        mode.action = #selector(changeTextMode)
        status.font = .systemFont(ofSize: 12, weight: .medium)
        status.lineBreakMode = .byTruncatingTail
        status.widthAnchor.constraint(equalToConstant: 112).isActive = true
        if usable.width >= 540 { strip.addArrangedSubview(status) }
        strip.addArrangedSubview(mode)
        for (button, action) in [(copySelection, #selector(copySelected)),
                                 (copyAll, #selector(copyEverything)),
                                 (translate, #selector(translateSelected))] {
            button.target = self
            button.action = action
            button.isEnabled = false
            button.refusesFirstResponder = true
            strip.addArrangedSubview(button)
        }
        let hint = "关闭（Esc）"
        let close = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: hint)!,
                             target: self, action: #selector(closeNow))
        close.isBordered = false
        close.refusesFirstResponder = true
        close.toolTip = hint
        strip.addArrangedSubview(close)
        let size = strip.fittingSize
        bar.frame.size = size
        strip.frame = bar.bounds
        root.addSubview(bar)
        placeContent(showImage: true)
    }

    func present(text: String, analysis: ImageAnalysis?) {
        reader.string = text
        reader.setSelectedRange(NSRange(location: 0, length: 0))
        reader.scrollToBeginningOfDocument(nil)
        live.analysis = analysis
        live.selectableItemsHighlighted = true
        live.setContentsRectNeedsUpdate()
        mode.isEnabled = analysis != nil
        mode.selectedSegment = analysis == nil ? 1 : 0
        copyAll.isEnabled = true
        changeTextMode()
    }

    /// Preserve the original position and scale when possible. A small snippet
    /// can grow up to 2×. A spanning crop fits into its main display as a unit.
    private func placeContent(showImage: Bool) {
        let gap: CGFloat = 10
        let reserved = gap + bar.frame.height
        let maxHeight = max(1, usable.height - reserved)
        let width: CGFloat, height: CGFloat
        if showImage {
            let zoom = max(1, min(2, 360 / crop.width, 100 / crop.height))
            let scale = min(zoom, usable.width / crop.width, maxHeight / crop.height)
            width = max(1, (crop.width * scale).rounded(.down))
            height = max(1, (crop.height * scale).rounded(.down))
        } else {
            width = min(usable.width, max(bar.frame.width, min(760, crop.width)))
            height = min(maxHeight, max(160, min(520, crop.height)))
        }
        let centeredY = (crop.midY - height / 2).rounded()
        let above = centeredY - usable.minY < reserved && crop.midY < usable.midY
        let minY = usable.minY + (above ? 0 : reserved)
        let maxY = usable.maxY - height - (above ? reserved : 0)
        let content = NSRect(x: min(max((crop.midX - width / 2).rounded(), usable.minX), usable.maxX - width),
                             y: min(max(centeredY, minY), maxY), width: width, height: height)
        let toolbar = NSRect(x: min(max((content.midX - bar.frame.width / 2).rounded(), usable.minX),
                                    usable.maxX - bar.frame.width),
                             y: above ? content.maxY + gap : content.minY - reserved,
                             width: bar.frame.width, height: bar.frame.height)
        let frame = content.union(toolbar)
        setFrame(frame, display: false)
        let local = content.offsetBy(dx: -frame.minX, dy: -frame.minY)
        if showImage {
            photo.frame = local
            live.frame = local
            live.setContentsRectNeedsUpdate()
        } else {
            scroll.frame = local
        }
        bar.frame = toolbar.offsetBy(dx: -frame.minX, dy: -frame.minY)
        invalidateShadow()
    }

    @objc private func changeTextMode() {
        let page = mode.selectedSegment == 0
        live.isHidden = !page
        scroll.isHidden = page
        photo.isHidden = !page
        placeContent(showImage: page)
        if page { makeFirstResponder(live) } else { makeFirstResponder(reader) }
        refreshSelection()
    }

    private var selected: String {
        if scroll.isHidden { return live.selectedText }
        let text = reader.string
        guard let range = Range(reader.selectedRange(), in: text) else { return "" }
        return String(text[range])
    }

    private func refreshSelection() {
        guard copyAll.isEnabled else { return }
        let hasText = !selected.isEmpty
        copySelection.isEnabled = hasText
        translate.isEnabled = hasText && translateText != nil
        status.stringValue = hasText ? "已选中文字" : "拖动选择文字"
    }

    func textSelectionDidChange(_ overlayView: ImageAnalysisOverlayView) { refreshSelection() }
    func textViewDidChangeSelection(_ notification: Notification) { refreshSelection() }

    @objc private func copySelected() {
        let text = selected
        if !text.isEmpty { copyText?(text) }
    }
    @objc private func copyEverything() { copyText?(reader.string) }
    @objc private func translateSelected() {
        let text = selected
        guard !text.isEmpty else { return }
        let p = NSEvent.mouseLocation
        translateText?(text, frame.contains(p) ? p : NSPoint(x: frame.midX, y: frame.midY))
    }
    @objc private func closeNow() { closePage?() }
    override func performClose(_ sender: Any?) { closeNow() }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        if event.keyCode == 53 { closeNow(); return true }
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else {
            return false
        }
        switch event.keyCode {
        case 13: closeNow()
        case 8: copySelected()
        case 0:
            if scroll.isHidden {
                let text = live.text
                if !text.isEmpty { live.selectedRanges = [text.startIndex..<text.endIndex] }
            } else { reader.selectAll(nil) }
            refreshSelection()
        default: return false
        }
        return true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleKey(event) || super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if !handleKey(event) { super.sendEvent(event) }
    }
}
