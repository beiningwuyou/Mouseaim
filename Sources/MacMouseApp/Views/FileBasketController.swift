import AppKit
import MacMouseCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class FileBasketController: ObservableObject {
    enum CopyKind: String {
        case files = "文件"
        case paths = "路径"
        case names = "文件名"
        case text = "文本"
    }

    var onTransfer: (([URL], Bool) -> Void)?
    var onClear: (() -> Void)?
    var onTextCopied: ((String, Int) -> Void)?
    var onClipboardImage: ((Data, Int) -> Void)?
    var onFeedback: ((String) -> Void)?
    @Published var onPasteRequest: (() -> Void)?
    @Published private(set) var selection: Set<String> = []
    @Published private(set) var contents: FileBasket {
        didSet {
            guard oldValue.items != contents.items else { return }
            if !selection.isEmpty { selection.formIntersection(contents.items.map(\.id)) }
            if contents.items.isEmpty { pasteKind = .files }
            if oldValue.items.count != contents.items.count { updatePanelSize() }
            invalidateOutput()
        }
    }
    @Published private(set) var message = ""
    @Published private(set) var isError = false
    @Published private(set) var archiving = false
    @Published fileprivate(set) var targeted = false
    @Published private(set) var collecting = false
    @Published private(set) var copiedKind: CopyKind?
    @Published private(set) var readingText = false
    @Published private(set) var pasteKind = CopyKind.files
    @Published private var textCopy: (change: Int, items: [FileBasket.Item])?
    private var lastFileCopy: (change: Int, urls: Set<URL>)?
    private var textTask: Task<Void, Never>?
    var panelSize: CGSize { BasketGrid.panelSize(for: contents.items.count) }
    var scopeLabel: String {
        let count = contents.items.count
        return selection.isEmpty ? "全部 \(count) 项" : "已选 \(selection.count) / \(count) 项"
    }

    var pasteLabel: String { "粘贴" + pasteKind.rawValue }
    var requiresRecopy: Bool { pasteKind != .files && textCopy == nil }
    var pasteHelp: String {
        if requiresRecopy { return recopyHint }
        if pasteKind == .files {
            return selection.isEmpty ? "先点入对话框，再粘贴中转站中的全部文件"
                : "粘贴选中的 \(selection.count) 项"
        }
        return "粘贴刚复制的\(pasteKind.rawValue)，只粘贴文字"
    }
    private var recopyHint: String {
        if pasteKind == .paths {
            return selection.isEmpty ? "请重新复制全部 \(contents.items.count) 条路径。"
                : "请重新复制选中的 \(selection.count) 条路径。"
        }
        return "请重新复制\(pasteKind.rawValue)。"
    }

    private func invalidateOutput() {
        sharePicker?.close()
        cancelTextRead()
        // Keep the user's chosen output kind even when the selection changes.
        // Only a fresh copy can authorize a text paste for the new scope.
        textCopy = nil
        status("")
    }

    func setSelection(_ ids: Set<String>) {
        let valid = ids.intersection(contents.items.map(\.id))
        guard valid != selection else { return }
        selection = valid
        invalidateOutput()
    }

    func toggleSelection(_ item: FileBasket.Item) {
        guard contents.items.contains(item) else { return }
        setSelection(selection.symmetricDifference([item.id]))
    }

    func clearSelection() { setSelection([]) }
    func selectAll() { setSelection(Set(contents.items.map(\.id))) }

    /// Selection is a filter. Click order must not reorder a batch.
    private var actionItems: [FileBasket.Item] {
        selection.isEmpty ? contents.items : contents.items.filter { selection.contains($0.id) }
    }

    func isTemporary(_ item: FileBasket.Item) -> Bool {
        let directory = item.url.deletingLastPathComponent()
        guard directory.deletingLastPathComponent().standardizedFileURL.path ==
              FileManager.default.temporaryDirectory.standardizedFileURL.path else { return false }
        let name = directory.lastPathComponent
        return name.hasPrefix("Mouseaim-Basket-") || name.hasPrefix("Mouseaim-Photos-")
    }
    weak var shareAnchor: NSView?
    private var sharePicker: BasketSharePicker?
    private var panel: BasketPanel?
    private var strip: CollectionPanel?
    private let pasteboard: NSPasteboard
    private let showWindows: Bool
    private var resetCopy: Task<Void, Never>?
    private var attachments: [FileBasketAttachment] = []
    // Until the URL has been handed out, only keep the newest raster per pin.
    // After handoff, allow recipients to read the old URL lazily until shutdown.
    private var unpublished: [FileBasket.Item: FileBasketAttachment] = [:]
    // Only downsample data explicitly sent to the basket. Never open files to
    // generate previews on receipt of an external Finder handoff.
    private(set) var thumbnails: [FileBasket.Item: NSImage] = [:]
    private(set) var textPreviews: [FileBasket.Item: String] = [:]
    // Reserve one slot per gesture. Finder and image requests can finish in
    // either order, but only a fully resolved prefix may enter the basket.
    private enum Addition {
        case urls([URL])
        case attachment(Result<FileBasketAttachment, Error>, CGImage?, String?)
    }
    private struct Slot {
        let token = UUID()
        let imageID: UUID?
        let announce: Bool
        var result: Addition?
    }
    private var pending: [Slot] = []
    private var images: [UUID: FileBasket.Item] = [:]
    // Group pin writes that finish out of order into one notice, after the
    // most recent revision has actually entered the basket.
    private var collectedPins: Set<UUID> = []
    private var pendingWrites = 0
    var isBusy: Bool { archiving || collecting || pendingWrites > 0 }

    init(previewURLs: [URL] = [], pasteboard: NSPasteboard = .general, showWindows: Bool = true) {
        contents = FileBasket(previewURLs)
        self.pasteboard = pasteboard
        self.showWindows = showWindows
    }

    func contains(_ point: CGPoint) -> Bool {
        [panel as NSPanel?, strip].contains { window in
            guard let window, window.isVisible else { return false }
            return window.frame.contains(point)
        }
    }

    private func hideStrip() {
        guard let strip else { return }
        sharePicker?.close()
        strip.orderOut(nil)
        strip.contentView = nil
        self.strip = nil
    }

    func collapse() {
        guard let panel, panel.attachedSheet == nil else { return }
        let frame = panel.frame
        closePanel()
        showStrip(replacing: frame)
    }

    private func showStrip(replacing expanded: CGRect) {
        guard showWindows, panel == nil else { return }
        if let strip { strip.orderFrontRegardless(); return }
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
        let view = BasketHost(rootView: BasketCollectionBar(basket: self))
        let size = view.fittingSize
        let bounds = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let frame = BasketPlacement.resized(expanded, to: size, in: bounds)
        let strip = CollectionPanel(contentRect: frame.integral, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
        strip.title = "中转站"
        strip.isReleasedWhenClosed = false
        strip.isRestorable = false
        strip.isFloatingPanel = true
        strip.becomesKeyOnlyIfNeeded = true
        strip.hidesOnDeactivate = false
        strip.isOpaque = false
        strip.backgroundColor = .clear
        strip.hasShadow = true
        strip.animationBehavior = .none
        strip.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        strip.contentView = view
        self.strip = strip
        strip.presentPalette()
    }

    /// Change the frame and native drop surface together. Interpolating them
    /// independently can make live drags miss their visual destination.
    private func updatePanelSize() {
        guard let panel, panel.frame.size != panelSize, let screen = panel.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let frame = BasketPlacement.resized(panel.frame, to: panelSize, in: visible)
        panel.setFrame(frame, display: true)
    }

    func show() { present(nearPointer: false) }
    func showForDrop() { present(nearPointer: true) }

    private func present(nearPointer: Bool) {
        guard showWindows else { return }
        let compactFrame = strip?.frame
        hideStrip()
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let size = panelSize
        // Keep a manually positioned panel stable across repeated collections.
        if let panel, !nearPointer, screen.visibleFrame.contains(panel.frame) {
            panel.orderFrontRegardless()
            return
        }
        let frame: CGRect
        if let compactFrame, !nearPointer, screen.frame.intersects(compactFrame) {
            frame = BasketPlacement.resized(compactFrame, to: size, in: bounds)
        } else {
            let windows = nearPointer ? [] : BasketPlacement.visibleWindows(in: bounds)
            frame = BasketPlacement.frame(size: size, in: bounds, near: point, avoiding: windows)
        }
        if let panel {
            panel.setFrame(frame, display: false)
            panel.orderFrontRegardless()
            return
        }
        let panel = BasketPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.title = "中转站"
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.basket = self
        let surface = BasketDropSurface(frame: NSRect(origin: .zero, size: frame.size))
        surface.basket = self
        surface.registerForDraggedTypes([.fileURL])
        let view = BasketHost(rootView: FileBasketView(basket: self))
        view.sizingOptions = []
        view.frame = surface.bounds
        view.autoresizingMask = [.width, .height]
        surface.addSubview(view)
        panel.contentView = surface
        self.panel = panel
        // Do not borrow key focus from the app that owns the ongoing file drag.
        panel.presentPalette()
    }

    private func closePanel() {
        sharePicker?.close()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        targeted = false
    }

    func hide() {
        cancelTextRead()
        closePanel()
        hideStrip()
        status("")
    }

    func shutdown() {
        clear()
        hide()
        attachments.removeAll()
    }

    /// Retain each gesture’s position while waiting for a cloud export or browser read.
    func beginCollection(showLoading: Bool = true) -> UUID {
        let token = reserve(announce: true)
        // A cloud-backed Photos export can take several seconds.
        if showLoading && showWindows && strip == nil && panel == nil {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard let self, self.pending.contains(where: { $0.token == token }) else { return }
                self.show()
            }
        }
        return token
    }

    func finishCollection(_ token: UUID, urls: [URL]) {
        guard resolve(token, .urls(urls)) else { return }
        if !urls.isEmpty { show() }
    }

    func finishCollection(_ token: UUID, web: BrowserBasketSelection.Content) {
        guard pending.contains(where: { $0.token == token && $0.result == nil }) else { return }
        switch web {
        case .text(let text):
            materialize(token: token, text: text) { try FileBasketAttachment(text: text) }
        case .image(let data):
            materialize(token: token, image: data) { try FileBasketAttachment(image: data) }
        }
        show()
    }

    func collect(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        finishCollection(beginCollection(), urls: urls)
    }

    func collectImage(_ png: Data, id: UUID) {
        if !hasCollectedImage(id) { collectedPins.insert(id) }
        refreshImage(png, id: id)
        show()
    }

    /// Live pins already push revisions through refreshCollectedImage. Repeating
    /// the same gesture should not give an unchanged pin a new temporary path.
    func collectImages(_ batch: [(UUID, Data)]) {
        guard !batch.isEmpty else { return }
        var duplicate = true
        for (id, png) in batch {
            if pending.contains(where: { $0.imageID == id }) || images[id]?.isAvailable == true { continue }
            duplicate = false
            collectImage(png, id: id)
        }
        if duplicate {
            show()
            onFeedback?("贴图已在中转站中")
        }
    }

    func hasCollectedImage(_ id: UUID) -> Bool {
        images[id] != nil || pending.contains { $0.imageID == id }
    }

    func refreshCollectedImage(_ png: Data?, id: UUID) {
        guard hasCollectedImage(id) else { return }
        if let png {
            refreshImage(png, id: id)
        } else {
            forgetImage(id)
            status("图片无法更新，已移除旧图。", error: true)
            drain()
        }
    }

    private func refreshImage(_ png: Data, id: UUID) {
        materialize(image: png, id: id) { try FileBasketAttachment(image: png) }
    }

    private func forgetImage(_ id: UUID) {
        collectedPins.remove(id)
        pending.removeAll { $0.imageID == id }
        if let old = images.removeValue(forKey: id) {
            unpublished.removeValue(forKey: old)
            thumbnails.removeValue(forKey: old)
            contents.remove(old)
        }
    }

    func add(_ urls: [URL]) {
        resolve(reserve(), .urls(urls))
        if panel == nil { show() }
    }

    private func insert(_ urls: [URL], announce: Bool) {
        guard !urls.isEmpty else { return }
        let oldCount = contents.items.count
        let skipped = contents.add(urls)
        let added = contents.items.count - oldCount
        if skipped > 0 {
            let prefix = added > 0 ? "已收集 \(added) 项，" : ""
            status("\(prefix)跳过 \(skipped) 个无法访问的项目。", error: true)
        } else if added == 0 {
            status("这些项目已在中转站中。")
        } else {
            status("")
        }
        guard announce else { return }
        if skipped > 0 || added == 0 {
            onFeedback?(message)
        } else {
            let label = added == 1 ? Self.shortName(contents.items[oldCount].url) : "\(added) 项"
            announceCollection(label)
        }
    }

    private static func shortName(_ url: URL) -> String {
        let title = url.lastPathComponent.components(separatedBy: .newlines).joined(separator: " ")
        return title.count > 22 ? "\(title.prefix(12))…\(title.suffix(8))" : title
    }

    private func announceCollection(_ label: String) {
        let count = contents.items.count
        onFeedback?("已收集 \(label) · 共 \(count) 项" + (requiresRecopy ? "\n\(recopyHint)" : ""))
    }

    func addImage(_ data: Data, id: UUID? = nil) {
        if panel == nil { show() }
        materialize(image: data, id: id) { try FileBasketAttachment(image: data) }
    }

    func addText(_ text: String) {
        if panel == nil { show() }
        materialize(text: text) { try FileBasketAttachment(text: text) }
    }

    private func reserve(imageID: UUID? = nil, announce: Bool = false) -> UUID {
        cancelTextRead()
        let slot = Slot(imageID: imageID, announce: announce)
        if let imageID, let index = pending.firstIndex(where: { $0.imageID == imageID }) {
            // A quick second edit supersedes the old write, retaining its place.
            pending[index] = slot
        } else {
            pending.append(slot)
        }
        collecting = true
        status("")
        return slot.token
    }

    private func materialize(token reserved: UUID? = nil, image: Data? = nil, id: UUID? = nil, text: String? = nil,
                             _ make: @escaping @Sendable () throws -> FileBasketAttachment) {
        let token = reserved ?? reserve(imageID: id)
        pendingWrites += 1
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Result(catching: make) }.value
            var thumbnail: CGImage?
            if let image, case .success = result {
                thumbnail = await ClipboardThumbnails.shared.thumbnail(image, maxPixelSize: Int(BasketGrid.thumbnailWidth * 2))
            }
            guard let self else { return }
            self.pendingWrites -= 1
            let preview = text.map { $0.prefix(72).split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            self.resolve(token, .attachment(result, thumbnail, preview))
        }
    }

    @discardableResult
    private func resolve(_ token: UUID, _ result: Addition) -> Bool {
        guard let index = pending.firstIndex(where: { $0.token == token && $0.result == nil }) else { return false }
        pending[index].result = result
        drain()
        return true
    }

    private func drain() {
        while let slot = pending.first, let result = slot.result {
            pending.removeFirst()
            switch result {
            case .urls(let urls):
                insert(urls, announce: slot.announce)
            case let .attachment(result, thumbnail, preview):
                do {
                    let file = try result.get()
                    let old = slot.imageID.flatMap { images[$0] }
                    let wasSelected = old.map { selection.contains($0.id) } ?? false
                    let copiedPath = pasteKind == .paths && old.map { textCopy?.items.contains($0) == true } == true
                    let copiedFile = lastFileCopy?.change == pasteboard.changeCount
                        && old.map { lastFileCopy?.urls.contains($0.url) == true } == true
                    guard let item = contents.addAttachment(file, replacing: old) else {
                        throw CocoaError(.fileReadUnknown)
                    }
                    if let old {
                        if wasSelected { selection.insert(item.id) }
                        unpublished.removeValue(forKey: old)
                        thumbnails.removeValue(forKey: old)
                    }
                    if let id = slot.imageID {
                        images[id] = item
                        unpublished[item] = file
                    } else {
                        attachments.append(file)
                    }
                    if let thumbnail { thumbnails[item] = NSImage(cgImage: thumbnail, size: .zero) }
                    if let preview { textPreviews[item] = preview }
                    if slot.announce { announceCollection(preview == nil ? "网页图片" : "网页选文") }
                    if copiedPath { onFeedback?("贴图已更新，请重新复制路径。") }
                    if copiedFile {
                        lastFileCopy = nil
                        onFeedback?("贴图已更新，剪贴板仍是旧文件，请重新复制。")
                    }
                    status(requiresRecopy ? "" : "临时文件将在退出时清理，需保留可选「复制到」。")
                } catch {
                    // Never leave an older, potentially unredacted revision in the group.
                    if let id = slot.imageID { forgetImage(id) }
                    status(error.localizedDescription, error: true)
                }
            }
        }
        collecting = !pending.isEmpty
        if !collecting && !collectedPins.isEmpty {
            let count = collectedPins.count
            collectedPins.removeAll()
            announceCollection("\(count) 张贴图")
        }
    }

    func updateAfterMove(_ mapping: [URL: URL]) {
        let previousSelection = selection
        let moved = contents.updateAfterMove(mapping)
        let remaining = Set(contents.items)
        for (old, new) in moved {
            if previousSelection.contains(old.id) { selection.insert(new.id) }
            if let image = thumbnails.removeValue(forKey: old) { thumbnails[new] = image }
            if let text = textPreviews.removeValue(forKey: old) { textPreviews[new] = text }
        }
        unpublished = unpublished.filter { remaining.contains($0.key) }
        thumbnails = thumbnails.filter { remaining.contains($0.key) }
        textPreviews = textPreviews.filter { remaining.contains($0.key) }
        images = images.mapValues { moved[$0] ?? $0 }.filter { remaining.contains($0.value) }
        status("")
    }

    func remove(_ item: FileBasket.Item) {
        guard contents.items.contains(item) else { return }
        if let id = images.first(where: { $0.value == item })?.key {
            forgetImage(id)
            drain()
        } else {
            thumbnails.removeValue(forKey: item)
            textPreviews.removeValue(forKey: item)
            contents.remove(item)
        }
        status("")
    }

    func clear() {
        cancelTextRead()
        pending.removeAll()
        collectedPins.removeAll()
        lastFileCopy = nil
        onClear?()
        collecting = false
        unpublished.removeAll()
        images.removeAll()
        thumbnails.removeAll()
        textPreviews.removeAll()
        contents.clear()
        hideStrip()
        status("已清空中转站，原文件保留。")
    }

    func chooseFiles() {
        guard let panel, panel.attachedSheet == nil else { return }
        let picker = NSOpenPanel()
        picker.canChooseFiles = true
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = true
        picker.resolvesAliases = false
        picker.prompt = "添加"
        picker.beginSheetModal(for: panel) { [weak self] result in
            guard result == .OK, self?.panel === panel else { return }
            self?.add(picker.urls)
        }
    }

    func addFromClipboard() {
        let stamp = pasteboard.changeCount
        guard let content = ClipboardHistory.readContent(from: pasteboard),
              stamp == pasteboard.changeCount else {
            status("剪贴板内容不可用、受保护或过大。", error: true)
            return
        }
        switch content {
        case .files(let urls): add(urls)
        case .image(let data, _, _, _):
            if let onClipboardImage { onClipboardImage(data, stamp) }
            else { addImage(data) }
        case .text(let text): addText(text)
        }
    }

    private func readyItems(_ item: FileBasket.Item? = nil) -> [FileBasket.Item] {
        guard !collecting else {
            status("正在准备文件，请稍后再试。")
            return []
        }
        // A drag may have started on a thumbnail just before a pin was redacted.
        if let item, !contents.items.contains(item) { return [] }
        let items = item.map { [$0] } ?? actionItems
        return available(items) ? items : []
    }

    private func available(_ items: [FileBasket.Item]) -> Bool {
        if let unavailable = items.first(where: { !$0.isAvailable }) {
            status("「\(unavailable.url.lastPathComponent)」已移动或更换，请重新添加。", error: true)
            return false
        }
        return !items.isEmpty
    }

    private func retainAttachments(_ items: [FileBasket.Item]) {
        for item in items {
            if let file = unpublished.removeValue(forKey: item) { attachments.append(file) }
        }
    }

    func readyURLs(_ item: FileBasket.Item? = nil) -> [URL] {
        let items = readyItems(item)
        retainAttachments(items)
        return items.map(\.url)
    }

    func dragURLs(_ item: FileBasket.Item) -> [URL] {
        // Only a tile can start a drag. Recheck the pressed revision because
        // an edit, move or clear may have invalidated it during mouse-down.
        guard contents.items.contains(item) else { return [] }
        return selection.contains(item.id) ? readyURLs() : readyURLs(item)
    }

    func reveal(_ item: FileBasket.Item) {
        let urls = readyURLs(item)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    func copyAll() {
        _ = copyToPasteboard()
    }

    func pasteAll() {
        guard let onPasteRequest, !collecting, !readingText else { return }
        if pasteKind == .files {
            guard copyToPasteboard() else { return }
        } else {
            // Never replace an explicit text copy with file attachments or
            // paste a newer copy made in another app.
            guard let textCopy else {
                status("请先重新复制\(pasteKind.rawValue)。", error: true)
                return
            }
            guard available(textCopy.items) else { return }
            guard pasteboard.changeCount == textCopy.change else {
                self.textCopy = nil
                status("剪贴板已更改，请重新复制\(pasteKind.rawValue)。", error: true)
                return
            }
        }
        onPasteRequest()
    }

    private func copyToPasteboard() -> Bool {
        cancelTextRead()
        let urls = readyURLs()
        guard !urls.isEmpty else { return false }
        pasteboard.clearContents()
        guard pasteboard.writeObjects(urls.map { $0 as NSURL }) else {
            status("无法写入剪贴板，请重试。", error: true)
            return false
        }
        pasteKind = .files
        lastFileCopy = (pasteboard.changeCount, Set(urls))
        textCopy = nil
        didCopy(.files, "已复制 \(urls.count) 项，可在对话框中右键粘贴。")
        return true
    }

    func copyPaths(_ item: FileBasket.Item? = nil) {
        copyList(.paths, item: item)
    }

    func copyNames(_ item: FileBasket.Item? = nil) {
        copyList(.names, item: item)
    }

    private func copyList(_ kind: CopyKind, item: FileBasket.Item?) {
        let items = readyItems(item)
        guard !items.isEmpty else { return }
        beginTextCopy(kind)
        let urls = items.map(\.url)
        if urls.contains(where: { url in
            let value = kind == .paths ? url.path : url.lastPathComponent
            return value.rangeOfCharacter(from: .newlines) != nil
        }) {
            status("\(kind.rawValue)中含有换行符，无法按行复制。", error: true)
            return
        }
        let text = kind == .paths ? FinderFileOperations.formatPaths(urls) : FinderFileOperations.formatFileNames(urls)
        writeText(text, items: items)
    }

    func copyTextContents() {
        let items = readyItems()
        guard !items.isEmpty else { return }
        beginTextCopy(.text)
        readingText = true
        let change = pasteboard.changeCount
        textTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let read = Task.detached(priority: .userInitiated) { try BasketText.combined(items) }
            let result = await withTaskCancellationHandler {
                await read.result
            } onCancel: {
                read.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            self.textTask = nil
            self.readingText = false
            guard self.available(items) else { return }
            guard self.pasteboard.changeCount == change else {
                self.status("剪贴板已有新内容，请重新复制文本。", error: true)
                return
            }
            do {
                self.writeText(try result.get(), items: items)
            } catch {
                self.status(error.localizedDescription, error: true)
            }
        }
    }

    private func cancelTextRead() {
        guard let textTask else { return }
        textTask.cancel()
        self.textTask = nil
        readingText = false
    }

    private func beginTextCopy(_ kind: CopyKind) {
        cancelTextRead()
        status("")
        pasteKind = kind
        textCopy = nil
    }

    private func writeText(_ text: String, items: [FileBasket.Item]) {
        let change = pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string), pasteboard.changeCount == change else {
            status("无法写入剪贴板，请重试。", error: true)
            return
        }
        let kind = pasteKind
        lastFileCopy = nil
        if kind == .paths { retainAttachments(items) }
        textCopy = (change, items)
        onTextCopied?(text, change)
        let temporary = kind == .paths ? items.filter { isTemporary($0) }.count : 0
        let summary: String
        switch kind {
        case .paths: summary = "已复制 \(items.count) 条路径"
        case .names: summary = "已复制 \(items.count) 个文件名"
        case .text: summary = "已复制 \(items.count) 个文件的文本"
        case .files: return
        }
        if temporary > 0 {
            let warning = "含 \(temporary) 个临时文件，退出后路径失效。"
            didCopy(kind, "\(summary)。\(warning)")
            onFeedback?("\(summary)\n\(warning)")
        } else {
            didCopy(kind, "\(summary)。粘贴时只会插入文字。")
        }
    }

    private func didCopy(_ kind: CopyKind, _ message: String) {
        status(message)
        copiedKind = kind
        resetCopy = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            self?.copiedKind = nil
        }
    }

    func transfer(move: Bool) {
        let urls = readyURLs()
        guard !urls.isEmpty else { return }
        onTransfer?(urls, move)
    }

    func share() {
        guard !isBusy, !readingText, let anchor = shareAnchor, let window = anchor.window else { return }
        let items = readyItems()
        guard !items.isEmpty else { return }
        sharePicker?.close()
        archiving = true
        status("")
        Task { [weak self, weak window, weak anchor] in
            let result = await Task.detached(priority: .userInitiated) {
                Result { try FileBasketShare(items: items) }
            }.value
            guard let self else { return }
            self.archiving = false
            guard let window, window.isVisible, let anchor, anchor.window === window else { return }
            guard !self.collecting, self.actionItems == items, self.available(items) else {
                self.status("项目已变化，请核对后重新分享。", error: true)
                return
            }
            do {
                let share = try result.get()
                self.retainAttachments(items)
                let picker = BasketSharePicker(share: share) { [weak self] archives in
                    // A service may finish reading selected files after Clear.
                    self?.attachments.append(contentsOf: archives)
                }
                self.sharePicker = picker
                picker.show(at: anchor)
            } catch {
                self.status(error.localizedDescription, error: true)
            }
        }
    }

    func archive() {
        guard !archiving, let panel, panel.attachedSheet == nil, !readyURLs().isEmpty else { return }
        let items = actionItems
        let picker = NSSavePanel()
        picker.allowedContentTypes = [.zip]
        picker.nameFieldStringValue = "中转站.zip"
        picker.prompt = "压缩"
        picker.message = "保存为 ZIP 压缩包，同名项目将自动编号。请选择未被占用的文件名。"
        picker.beginSheetModal(for: panel) { [weak self] result in
            guard result == .OK, let self, self.panel === panel, let url = picker.url else { return }
            guard !self.collecting, self.actionItems == items else {
                self.status("暂存项目已变化，请重新压缩。", error: true)
                return
            }
            self.archiving = true
            self.status("")
            Task {
                defer { self.archiving = false }
                do {
                    try await Task.detached(priority: .userInitiated) {
                        guard items.allSatisfy(\.isAvailable) else {
                            throw CocoaError(.fileReadNoSuchFile)
                        }
                        try FileBasketArchive.create(items.map(\.url), at: url)
                    }.value
                    self.status("已保存「\(url.lastPathComponent)」。")
                } catch {
                    self.status(error.localizedDescription, error: true)
                }
            }
        }
    }

    private func status(_ message: String, error: Bool = false) {
        resetCopy?.cancel()
        resetCopy = nil
        copiedKind = nil
        self.message = message.isEmpty && requiresRecopy ? recopyHint : message
        isError = error
    }
}

/// Keep temporary folders private to a pending picker. A cancelled picker
/// releases the archives immediately. Forward only when a service was chosen.
@MainActor
private final class BasketSharePicker: NSObject, @preconcurrency NSSharingServicePickerDelegate {
    private let picker: NSSharingServicePicker
    private var archives: [FileBasketAttachment]
    private let onChoose: ([FileBasketAttachment]) -> Void

    init(share: FileBasketShare, onChoose: @escaping ([FileBasketAttachment]) -> Void) {
        picker = NSSharingServicePicker(items: share.urls)
        archives = share.archives
        self.onChoose = onChoose
        super.init()
        picker.delegate = self
    }

    func show(at view: NSView) { picker.show(relativeTo: view.bounds, of: view, preferredEdge: .minY) }
    func close() { picker.close() }
    func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        if service != nil { onChoose(archives) }
        archives.removeAll()
    }
}

private final class CollectionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class BasketHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
}

private final class BasketPanel: NSPanel {
    weak var basket: FileBasketController?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, attachedSheet == nil {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if modifiers.isEmpty && event.keyCode == 53 { basket?.hide(); return }
            if modifiers == .command {
                switch event.charactersIgnoringModifiers {
                case "c": basket?.copyAll(); return
                case "v": basket?.addFromClipboard(); return
                case "w": basket?.hide(); return
                default: break
                }
            }
        }
        super.sendEvent(event)
    }
}

/// Receive original file URLs directly from the drag pasteboard, preserving
/// Finder order and avoiding NSItemProvider's transient imported copies.
private final class BasketDropSurface: NSView {
    weak var basket: FileBasketController?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !(sender.draggingSource is BasketDragSource),
              sender.draggingSourceOperationMask.contains(.copy) else { return [] }
        basket?.targeted = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { basket?.targeted = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { basket?.targeted = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        basket?.targeted = false
        guard !(sender.draggingSource is BasketDragSource),
              sender.draggingSourceOperationMask.contains(.copy),
              let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty, let basket else { return false }
        basket.add(urls)
        return true
    }
}
