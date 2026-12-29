import AppKit
import ImageIO
import UniformTypeIdentifiers
import MacMouseCore

/// One identity follows the capture through its offer, floating window, history
/// and archive. The only exportable representation is the current flat image.
@MainActor
final class ScreenshotPins {
    /// The floating buttons can outlive a pin. Keep just the live offer in
    /// sync with edits, even when the user has already closed the editor.
    final class OfferedImage {
        let id: UUID?
        fileprivate(set) var png: Data?

        init(png: Data, id: UUID? = nil) {
            self.png = png
            self.id = id
        }
    }

    struct Delivery {
        let copied: Bool
        let image: OfferedImage?
        var needsOffer: Bool { image != nil }
        let pin: (() -> Void)?
        let batch: ScreenshotBatchAction?
    }

    @MainActor private final class Pin {
        let editor: PinnedImageController
        var draft: Bool { editor.isDraft }
        var png: Data?
        init(_ editor: PinnedImageController, png: Data?) {
            self.editor = editor
            self.png = png
        }
    }

    private let archive: CaptureArchive
    private let history: ClipboardHistory
    private let showWindows: Bool
    private weak var activeOffer: OfferedImage?
    private var pins: [UUID: Pin] = [:]
    private var order: [UUID] = []
    private var overviewVisible = false
    private var returning: (id: UUID, selection: [UUID])?
    private var picker: NSSharingServicePicker?
    private var exportDirectory: URL?
    private var hidingForCapture = false
    private var recording = false
    private var canDisplayPins: Bool { !recording && !hidingForCapture }
    private var saving: [UUID: Task<Void, Never>] = [:]
    var onFeedback: ((String) -> Void)?
    var onCountChanged: (() -> Void)?
    var onImageRevision: ((UUID, Data?) -> Void)?
    var onReviewedScreenshot: ((OfferedImage, Bool, ScreenshotBatchAction?) -> Bool)?
    private(set) lazy var recentScreenshots = ScreenshotBatch { [weak self] id in
        guard let pin = self?.pins[id] else { return true }
        return !pin.draft && !pin.editor.hasPendingText
    }
    var count: Int { pins.count }
    var draftIDs: [UUID] { order.filter { pins[$0]?.draft == true } }

    private(set) lazy var overview = PinOverviewController(
        onEdit: { [weak self] id in self?.editFromOverview(id) },
        onExport: { [weak self] ids in self?.export(ids) },
        onDismiss: { [weak self] in self?.leaveOverview() },
        onCloseAll: { [weak self] in self?.closeAllPins() }
    )

    init(archive: CaptureArchive, history: ClipboardHistory, showWindows: Bool = true) {
        self.archive = archive
        self.history = history
        self.showWindows = showWindows
    }

    func receive(png: Data, at point: CGPoint, stamp: Int) -> Delivery {
        let id = UUID()
        let mode = archive.behavior
        let draft = mode == .review
        activeOffer?.png = nil
        let image = OfferedImage(png: png, id: id)
        activeOffer = draft ? nil : image
        let copied = !draft && history.copyScreenshot(id: id, png: png, ifUnchanged: stamp)
        if !draft { archive.save(png, id: id) }
        let pin = { [weak self] in
            guard let self, let png = image.png else { return }
            guard let source = CGImageSourceCreateWithData(png as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                self.onFeedback?("无法打开这张截图。")
                return
            }
            self.pin(image, id: id, at: point, draft: draft, png: png)
        }
        if mode != .offer { pin() }
        if draft && !recording { onFeedback?("隐私截图尚未存档。编辑后点「复制并存档」。") }
        else if draft { onFeedback?("录屏结束后将显示待编辑的截图。") }
        else if !copied { onFeedback?("未覆盖剪贴板，截图仍会存档。") }
        let batch = draft ? nil : recentScreenshots.append(id, png: png)
        return Delivery(copied: copied, image: draft ? nil : image, pin: mode == .offer ? pin : nil, batch: batch)
    }

    func pin(_ image: CGImage, id: UUID, at point: CGPoint, draft: Bool = false, png: Data? = nil) {
        leaveOverview()
        if let existing = pins[id] {
            guard canDisplayPins else {
                if recording { onFeedback?("录屏结束后将恢复贴图。") }
                return
            }
            existing.editor.edit()
            return
        }
        let editor = PinnedImageController(
            image: image, draft: draft,
            onChange: { [weak self] _ in self?.changed(id) },
            onCopy: { [weak self] in self?.copy(id) },
            onShare: { [weak self] view in self?.share(id, from: view) },
            onSelect: { [weak self] in self?.showOverview(selection: [id]) },
            onClose: { [weak self] in self?.close(id) }
        )
        editor.onBeginEditing = { [weak self] in
            guard let self else { return }
            if self.returning?.id != id { self.returning = nil }
            for (key, other) in self.pins where key != id { other.editor.finishEditing() }
        }
        editor.onDone = { [weak self] in
            if self?.pins[id]?.draft == true { self?.saveDraft(id, copy: true, finish: true) }
        }
        editor.onFinishEditing = { [weak self] in self?.resumeSelection(after: id) }
        let offset = CGFloat(pins.count % 10) * 18
        pins[id] = Pin(editor, png: png)
        order.append(id)
        if showWindows {
            editor.show(at: CGPoint(x: point.x + offset, y: point.y - offset), editing: draft, visible: canDisplayPins)
        }
        onCountChanged?()
    }

    func editor(for id: UUID) -> PinnedImageController? { pins[id]?.editor }

    /// Resolve overlapping pins by the receiving window, not their creation order.
    /// The editor bar and overview are not themselves collectible images.
    func pinsAtPoint(_ point: CGPoint, window: Int) -> [UUID]? {
        guard canDisplayPins else { return nil }
        if overviewVisible { return overview.pinsAtPoint(point, window: window) }
        return imageID(at: point, window: window).map { [$0] }
    }

    private func imageID(at point: CGPoint, window: Int) -> UUID? {
        Self.frontmostImage(at: point, window: window, ids: pins.keys) { pins[$0]?.editor.imageWindow }
    }

    static func frontmostImage(at point: CGPoint, window: Int, ids: some Sequence<UUID>,
                               imageWindow: (UUID) -> (number: Int, frame: CGRect)?) -> UUID? {
        var top = window
        for id in ids {
            guard let image = imageWindow(id), image.frame.contains(point) else { continue }
            if top <= 0 {
                top = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
                guard top > 0 else { return nil }
            }
            if image.number == top { return id }
        }
        return nil
    }

    func collect(_ ids: [UUID], in basket: FileBasketController) {
        let group = ids.compactMap { pins[$0] }
        guard !group.isEmpty, group.count == ids.count else { return }
        guard group.allSatisfy({ !$0.draft && !$0.editor.hasPendingText }) else {
            onFeedback?("请先完成贴图编辑，再双击右键收集。")
            return
        }
        do {
            let images = try group.map { try encoded($0) }
            basket.collectImages(Array(zip(ids, images)))
        } catch {
            onFeedback?("无法收集当前贴图，请重试。")
        }
    }

    /// Resolve the current pixels at click time, not when a history row or
    /// screenshot offer happened to be rendered. File imports are independent.
    func addToBasket(_ data: Data, id: UUID?, in basket: FileBasketController) {
        guard let id, let pin = pins[id] else {
            basket.addImage(data, id: id)
            return
        }
        guard !pin.draft, !pin.editor.hasPendingText else {
            onFeedback?("请先完成贴图编辑，再添加到中转站。")
            return
        }
        do {
            basket.addImage(try encoded(pin), id: id)
        } catch {
            onFeedback?("无法读取最新贴图，未添加到中转站。")
        }
    }

    func openImages() {
        let panel = NSOpenPanel()
        panel.prompt = "贴到桌面"
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .webP]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK else { return }
        let pointer = NSEvent.mouseLocation
        let urls = panel.urls
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        let inset = CGFloat(min(urls.count, 10) - 1) * 9
        let point = screen.map {
            CGPoint(x: $0.visibleFrame.midX - inset, y: $0.visibleFrame.midY + inset)
        } ?? pointer
        Task {
            var failures = 0
            for url in urls {
                let loaded = await Task.detached(priority: .userInitiated) { () -> (CGImage, Data)? in
                    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                          let w = props[kCGImagePropertyPixelWidth] as? Int,
                          let h = props[kCGImagePropertyPixelHeight] as? Int,
                          w > 0, h > 0, w <= ClipboardContent.maxPixels / h else { return nil }
                    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                   kCGImageSourceCreateThumbnailWithTransform: true,
                                                   kCGImageSourceThumbnailMaxPixelSize: max(w, h)]
                    guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary),
                          let data = try? RegionCapture.encodePNG(image) else { return nil }
                    return (image, data)
                }.value
                if let (image, data) = loaded { pin(image, id: UUID(), at: point, png: data) }
                else { failures += 1 }
            }
            if urls.count - failures > 1, canDisplayPins { showOverview() }
            if failures > 0 { onFeedback?("\(failures) 张图片无法打开或超过 4,800 万像素。") }
        }
    }

    private func encoded(_ pin: Pin) throws -> Data {
        if let png = pin.png { return png }
        let png = try RegionCapture.encodePNG(pin.editor.image)
        pin.png = png
        return png
    }

    private func changed(_ id: UUID) {
        guard let pin = pins[id] else { return }
        pin.png = nil
        guard !pin.draft else { return }
        do {
            let png = try encoded(pin)
            if activeOffer?.id == id { activeOffer?.png = png }
            recentScreenshots.revise(id, png: png)
            onImageRevision?(id, png)
            history.updateScreenshot(id: id, png: png)
            archive.save(png, id: id)
        } catch {
            if activeOffer?.id == id { activeOffer?.png = nil }
            recentScreenshots.revise(id, png: nil)
            onImageRevision?(id, nil)
            history.invalidateScreenshot(id: id)
            onFeedback?("编辑结果未能写入剪贴板或存档，请勿发送旧图。")
        }
    }

    func copy(_ id: UUID) {
        guard let pin = pins[id] else { return }
        if pin.draft {
            saveDraft(id, copy: true, finish: false)
            return
        }
        do {
            let png = try encoded(pin)
            if history.copyScreenshot(id: id, png: png) { onFeedback?("已复制当前图片") }
        } catch { onFeedback?("无法复制当前图片，请重试。") }
    }

    private func saveDraft(_ id: UUID, copy: Bool, finish: Bool) {
        guard let pin = pins[id], pin.editor.beginDraftSave() else { return }
        let stamp = copy ? history.pasteboardChangeCount : nil
        guard let png = try? encoded(pin) else {
            pin.editor.endDraftSave(saved: false)
            onFeedback?("截图未能存档，已保留草稿。请重试。")
            return
        }
        saving[id] = Task { [weak self, archive] in
            let saved = await archive.saveDraft(png, id: id)
            guard let self else { return }
            saving[id] = nil
            guard pins[id] === pin else { return }
            pin.editor.endDraftSave(saved: saved)
            guard saved else {
                onFeedback?("截图未能存档，已保留草稿。请检查存档位置和可用空间后重试。")
                return
            }
            if finish { pin.editor.finishEditing() }
            if let stamp {
                let copied = history.copyScreenshot(id: id, png: png, ifUnchanged: stamp)
                let batch = recentScreenshots.append(id, png: png)
                if finish, canDisplayPins, !overviewVisible, activeOffer == nil {
                    let image = OfferedImage(png: png, id: id)
                    if onReviewedScreenshot?(image, copied, batch) == true {
                        activeOffer = image
                        return
                    }
                }
                onFeedback?(copied ? "已复制并存档" : "已存档，未覆盖剪贴板。点「复制」可重新复制。")
            }
        }
    }

    func waitForDraftSaves() async {
        while let task = saving.values.first { await task.value }
    }

    /// The confirmation covers only the IDs shown at the time of the prompt.
    /// A quit-time save never publishes private images to the pasteboard.
    func saveDraftsForQuit(_ ids: [UUID]) async -> Bool {
        for id in ids {
            saveDraft(id, copy: false, finish: false)
            await saving[id]?.value
        }
        return draftIDs.isEmpty
    }

    func returnToDrafts() {
        let drafts = draftIDs
        guard let first = drafts.first, canDisplayPins else { return }
        if let pending = drafts.first(where: { pins[$0]?.editor.hasPendingText == true }) {
            leaveOverview()
            pins[pending]?.editor.edit()
        } else if drafts.count > 1 {
            showOverview(selection: drafts)
        } else {
            leaveOverview()
            pins[first]?.editor.edit()
        }
    }

    private func share(_ id: UUID, from view: NSView) {
        guard view.window != nil, let files = export([id]) else { return }
        let picker = NSSharingServicePicker(items: files)
        self.picker = picker
        picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
    }

    /// Give receiving apps immutable snapshots. They may read lazily, after the
    /// next edit or after the user closes a pin. Never substitute an archive URL.
    func export(_ ids: [UUID]) -> [URL]? {
        guard !ids.isEmpty, Set(ids).count == ids.count, ids.allSatisfy({ pins[$0] != nil }) else { return nil }
        guard !ids.contains(where: { pins[$0]?.draft == true }) else {
            onFeedback?("含未存档的隐私截图。请先点开图片，选择「复制并存档」再分享。")
            return nil
        }
        let fm = FileManager.default
        do {
            let root = exportDirectory ?? fm.temporaryDirectory.appendingPathComponent("Mouseaim-Pins-\(UUID())", isDirectory: true)
            if exportDirectory == nil {
                try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                exportDirectory = root
            }
            let group = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: group, withIntermediateDirectories: false)
            do {
                return try ids.enumerated().map { index, id in
                    guard let pin = pins[id] else { throw CocoaError(.fileNoSuchFile) }
                    let url = group.appendingPathComponent(String(format: "截图 %02d.png", index + 1))
                    try encoded(pin).write(to: url, options: .withoutOverwriting)
                    return url
                }
            } catch {
                try? fm.removeItem(at: group)
                throw error
            }
        } catch {
            onFeedback?("无法生成全部图片，已取消本次分享。")
            return nil
        }
    }

    func showOverview(selection: [UUID]? = nil) {
        guard !hidingForCapture else { return }
        guard !recording else { onFeedback?("录屏结束后将恢复贴图。"); return }
        guard saving.isEmpty else { onFeedback?("正在保存截图，请稍后再打开总览。"); return }
        guard !pins.isEmpty else { onFeedback?("还没有贴图。截图后点「贴图」，或从剪贴板历史贴出图片。"); return }
        returning = nil
        let items = order.compactMap { id -> PinOverviewController.Item? in
            guard let pin = pins[id] else { return nil }
            pin.editor.finishEditing()
            pin.editor.hide()
            return .init(id: id, image: pin.editor.image, draft: pin.draft)
        }
        overviewVisible = true
        if showWindows { overview.show(items: items, selection: selection, at: NSEvent.mouseLocation) }
        else { overview.prepare(items: items, selection: selection) }
    }

    private func leaveOverview() {
        guard overviewVisible else { return }
        overview.hide()
        overviewVisible = false
        guard canDisplayPins else { return }
        for id in order { pins[id]?.editor.reveal() }
    }

    private func editFromOverview(_ id: UUID) {
        returning = overview.selection.map { (id, $0) }
        leaveOverview()
        pins[id]?.editor.edit()
    }

    private func resumeSelection(after id: UUID) {
        guard let pending = returning, pending.id == id else { return }
        returning = nil
        if !pins.isEmpty { showOverview(selection: pending.selection.filter { pins[$0] != nil }) }
    }

    func contains(_ point: CGPoint) -> Bool {
        overview.contains(point) || pins.values.contains { $0.editor.contains(point) }
    }

    /// Hide visibly before interactive selection, so the user sees the same
    /// region that will be captured. Restore on cancellation as well as success.
    func beginSelection() -> Set<CGWindowID> {
        hidingForCapture = true
        leaveOverview()
        let ids = Set(pins.values.flatMap { $0.editor.windowIDs })
        for pin in pins.values { pin.editor.hide() }
        return ids
    }

    func endSelection() {
        guard hidingForCapture else { return }
        hidingForCapture = false
        guard !recording else { return }
        for id in order { pins[id]?.editor.reveal() }
    }

    func recordingChanged(_ active: Bool) {
        recording = active
        if active {
            leaveOverview()
            for pin in pins.values { pin.editor.hide() }
            return
        }
        guard !hidingForCapture else { return }
        for id in order { pins[id]?.editor.reveal() }
    }

    func close(_ id: UUID) {
        pins.removeValue(forKey: id)?.editor.close()
        order.removeAll { $0 == id }
        resumeSelection(after: id)
        onCountChanged?()
    }

    private func closeAllPins() {
        returning = nil
        overviewVisible = false
        overview.hide()
        for pin in pins.values { pin.editor.close() }
        pins.removeAll()
        order.removeAll()
        onCountChanged?()
    }

    func shutdown() {
        recentScreenshots.connect(to: nil)
        activeOffer?.png = nil
        picker = nil
        overview.hide()
        for pin in pins.values { pin.editor.close() }
        pins.removeAll()
        order.removeAll()
        if let exportDirectory { try? FileManager.default.removeItem(at: exportDirectory) }
        exportDirectory = nil
    }
}
