import AppKit
import ImageIO
import MacMouseCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ClipboardHistory: ObservableObject {
    typealias Entry = ClipboardHistoryBuffer.Entry

    var onFeedback: ((String) -> Void)?
    var onEnableRequested: (() -> Void)?
    var onArchiveText: ((String) -> Void)?
    @Published var onPin: ((CGImage, UUID) -> Void)?
    @Published var onAddToBasket: ((Entry) -> Void)?
    @Published private(set) var enabled = false
    @Published private(set) var needsPermission = false
    @Published private(set) var buffer = ClipboardHistoryBuffer() {
        didSet { if !query.isEmpty { updateSearch() } }
    }
    @Published var query = "" {
        didSet { updateSearch() }
    }
    @Published private var matchedIDs: Set<UUID>?
    @Published private(set) var searching = false
    @Published var confirmingClear = false
    private let pasteboard: NSPasteboard
    var pasteboardChangeCount: Int { pasteboard.changeCount }
    var privacy: PrivacyControls? {
        didSet {
            oldValue?.onClipboardBoundary = nil
            privacy?.onClipboardBoundary = { [weak self] in self?.skipPendingCopy() }
            if enabled { skipPendingCopy() }
        }
    }
    private let activeApplication: () -> String?
    private var skippedChange: Int?
    private var lastApplication: String?
    private var acceptsCopies: Bool {
        enabled && (privacy?.allows(.clipboard, app: activeApplication()) ?? true)
    }
    private var observedChange = 0
    // Track ownership in this process only. Never trust IDs advertised by another app.
    private var currentImage: (id: UUID, change: Int)?
    private var monitor: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private let searchWorker = ClipboardSearch()
    private var panel: ClipboardPanel?
    private var pasteTarget: BasketPaste.Target?
    private var pendingPaste: Task<Void, Never>?

    init(pasteboard: NSPasteboard = .general,
         activeApplication: @escaping () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }) {
        self.pasteboard = pasteboard
        self.activeApplication = activeApplication
    }

    private func skipPendingCopy() {
        guard enabled else { return }
        let change = pasteboard.changeCount
        reconcileRestoration(change)
        if observedChange != change { currentImage = nil }
        observedChange = change
        skippedChange = change
    }

    // NSPasteboard does not identify the copying application. Suppress pending
    // generations on both edges of a switch, even between two 400 ms polls.
    @objc private func activated(_ note: Notification) {
        let app = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
        applicationChanged(to: app)
    }

    func applicationChanged(to app: String?) {
        defer { lastApplication = app }
        guard let privacy, !privacy.clipboardExclusions.isEmpty else { return }
        if !privacy.allows(.clipboard, app: lastApplication) || !privacy.allows(.clipboard, app: app) {
            skipPendingCopy()
        }
    }

    func imageID(atChange change: Int) -> UUID? {
        reconcileRestoration(change)
        guard let currentImage, currentImage.change == change, pasteboard.changeCount == change else { return nil }
        return currentImage.id
    }

    // A user can resume editing a pin before the next poll, even with history off.
    private func reconcileRestoration(_ change: Int) {
        guard observedChange != change, pasteboard.changeCount == change else { return }
        var previous = change
        while let restored = TemporaryTextPaste.previousChange(for: pasteboard, change: previous),
              restored < previous {
            previous = restored
            if currentImage?.change == previous { currentImage?.change = change }
            if observedChange == previous { observedChange = change; break }
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != self.enabled else { return }
        self.enabled = enabled
        monitor?.cancel()
        monitor = nil
        if pasteboard.name == .general {
            let center = NSWorkspace.shared.notificationCenter
            center.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
            if enabled {
                lastApplication = activeApplication()
                center.addObserver(self, selector: #selector(activated(_:)),
                                   name: NSWorkspace.didActivateApplicationNotification, object: nil)
            }
        }
        guard enabled else {
            dismiss()
            clear()
            needsPermission = false
            return
        }
        // Never import what was copied before the user enabled the feature.
        observedChange = pasteboard.changeCount
        checkPermission()
        monitor = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                guard let self else { return }
                self.recordChanges()
            }
        }
    }

    private func checkPermission() {
        if #available(macOS 15.4, *) {
            // Allow the initial system prompt once. Never ask again on every copy.
            let behavior = pasteboard.accessBehavior
            let blocked = behavior == .ask || behavior == .alwaysDeny
            if needsPermission != blocked { needsPermission = blocked }
        }
    }

    func recordChanges() {
        guard enabled else { return }
        if let until = privacy?.pausedUntil, until <= Date() { privacy?.resume() }
        guard acceptsCopies else { skipPendingCopy(); return }
        let change = pasteboard.changeCount
        reconcileRestoration(change)
        guard change != observedChange else {
            if panel != nil && needsPermission { checkPermission() }
            return
        }
        // Temporary editor pastes aren't new copies.
        guard !TemporaryTextPaste.isTemporary(pasteboard, change: change) else { return }
        observedChange = change
        currentImage = nil
        checkPermission()
        guard !needsPermission else { return }
        let content = autoreleasepool { Self.readContent(from: pasteboard) }
        checkPermission()
        guard acceptsCopies, pasteboard.changeCount == change, let content else { return }
        if case .text(let text) = content {
            let isNew = !buffer.entries.contains { $0.content == content }
            if buffer.insert(content) != nil, isNew { onArchiveText?(text) }
        } else if let entry = buffer.insert(content), case .image = content {
            currentImage = (entry.id, change)
        }
    }

    static func readContent(from pasteboard: NSPasteboard) -> ClipboardContent? {
        guard let items = pasteboard.pasteboardItems, !items.isEmpty,
              items.count <= ClipboardContent.maxFileCount,
              items.allSatisfy({ item in
                  !item.types.contains { ClipboardContent.shouldIgnore(type: $0.rawValue) }
              }) else { return nil }

        // Finder also advertises names, paths and preview images. Preserve URLs
        // in their original order, without opening or reading the files.
        if items.contains(where: { $0.types.contains(.fileURL) }) {
            var urls: [URL] = []
            for item in items {
                guard let raw = item.string(forType: .fileURL),
                      let url = URL(string: raw), url.isFileURL, url.path.hasPrefix("/"),
                      (url.host ?? "").isEmpty || url.host == "localhost" else { return nil }
                urls.append(url)
            }
            return .files(urls)
        }

        if items.count == 1, let item = items.first {
            let supported = [UTType.png, .jpeg, .heic, .gif, .webP, .tiff]
                .map { NSPasteboard.PasteboardType($0.identifier) }
            if let type = item.availableType(from: supported) {
                guard let data = item.data(forType: type), data.count <= ClipboardContent.maxImageBytes,
                      let size = imageSize(data), size.width <= ClipboardContent.maxPixels / size.height else { return nil }
                return .image(data: data, type: type.rawValue, width: size.width, height: size.height)
            }
        }

        var text = ""
        for item in items {
            guard let value = item.string(forType: .string),
                  value.utf8.count <= ClipboardContent.maxTextBytes - text.utf8.count else { return nil }
            if !text.isEmpty { text += "\n" }
            text += value
        }
        return text.contains(where: { !$0.isWhitespace }) ? .text(text) : nil
    }

    private static func imageSize(_ data: Data, requirePNG: Bool = false) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              !requirePNG || (CGImageSourceGetType(source) as String? == UTType.png.identifier &&
                              CGImageSourceGetStatus(source) == .statusComplete),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        return (width, height)
    }

    private static func decodedImage(_ content: ClipboardContent) -> CGImage? {
        guard case let .image(data, _, width, height) = content,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height)
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Called by the original capture and explicit Copy. Private images never call
    /// this until the user finishes editing. Clipboard access doesn't require history.
    @discardableResult
    func copyScreenshot(id: UUID, png: Data, ifUnchanged stamp: Int? = nil) -> Bool {
        guard let size = Self.imageSize(png, requirePNG: true) else {
            onFeedback?("无法读取截图，请重新截取。")
            return false
        }
        let content = ClipboardContent.image(data: png, type: UTType.png.identifier,
                                             width: size.width, height: size.height)
        guard write(content, ifUnchanged: stamp) else { return false }
        currentImage = (id, observedChange)
        if acceptsCopies { buffer.insert(content, screenshotID: id) }
        else { skippedChange = observedChange }
        return true
    }

    /// If new pixels cannot be encoded, don't leave an unredacted revision
    /// available for pasting. Never clear something the user copied since.
    func invalidateScreenshot(id: UUID) {
        reconcileRestoration(pasteboard.changeCount)
        buffer.updateScreenshot(id, content: nil)
        guard let owner = currentImage, owner.id == id else { return }
        currentImage = nil
        if owner.change == pasteboard.changeCount { observedChange = pasteboard.clearContents() }
    }

    /// An edit updates only its own history row and pasteboard generation. A newer
    /// copy by the user wins even if the history poll hasn't observed it yet.
    func updateScreenshot(id: UUID, png: Data) {
        reconcileRestoration(pasteboard.changeCount)
        let owned = currentImage?.id == id && currentImage?.change == pasteboard.changeCount
        guard owned || buffer.entries.contains(where: { $0.screenshotID == id }) else { return }
        guard let size = Self.imageSize(png, requirePNG: true) else {
            invalidateScreenshot(id: id)
            onFeedback?("无法更新截图，请重新复制编辑后的图片。")
            return
        }
        let content = ClipboardContent.image(data: png, type: UTType.png.identifier,
                                             width: size.width, height: size.height)
        if enabled { buffer.updateScreenshot(id, content: acceptsCopies ? content : nil) }
        guard owned, let stamp = currentImage?.change else { return }
        guard write(content, ifUnchanged: stamp) else {
            if stamp == pasteboard.changeCount { invalidateScreenshot(id: id) }
            return
        }
        currentImage = (id, observedChange)
    }

    /// Keep intentional basket exports available in the session's history,
    /// without mirroring local paths or source files to the TXT archive.
    func recordBasketText(_ text: String, change: Int) {
        guard enabled, pasteboard.changeCount == change else { return }
        observedChange = change
        currentImage = nil
        if acceptsCopies { buffer.insert(.text(text)) }
    }

    /// RegionRecorder already writes a file URL. Insert synchronously so a quick
    /// second copy doesn't lose the recording before the next pasteboard poll.
    func recordRecording(_ url: URL, copied: Bool) {
        guard url.isFileURL else { return }
        if copied {
            observedChange = pasteboard.changeCount
            currentImage = nil
        }
        if acceptsCopies { buffer.insert(.files([url])) }
    }

    func pin(_ entry: Entry) {
        guard enabled, !searching, let onPin,
              let live = buffer.entries.first(where: { $0.id == entry.id }),
              let image = Self.decodedImage(live.content), let id = buffer.bindImage(id: live.id) else {
            onFeedback?("无法贴出这张图片，请重新复制。")
            return
        }
        dismiss()
        onPin(image, id)
    }

    func pinCurrentImage() {
        let stamp = pasteboard.changeCount
        reconcileRestoration(stamp)
        guard let onPin, let content = Self.readContent(from: pasteboard),
              let image = Self.decodedImage(content), pasteboard.changeCount == stamp else {
            onFeedback?("剪贴板中没有可贴出的图片。")
            return
        }
        let id: UUID
        if let owner = currentImage, owner.change == stamp {
            // The poll may already have inserted an external image. Reuse its row.
            id = buffer.bindImage(id: owner.id) ?? owner.id
        } else {
            id = UUID()
            if acceptsCopies, skippedChange != stamp { buffer.insert(content, screenshotID: id) }
        }
        currentImage = (id, stamp)
        observedChange = stamp
        dismiss()
        onPin(image, id)
    }

    var results: [Entry] {
        guard let matchedIDs else { return buffer.entries }
        return buffer.entries.filter { matchedIDs.contains($0.id) }
    }

    private func updateSearch() {
        searchTask?.cancel()
        searchTask = nil
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !search.isEmpty else {
            matchedIDs = nil
            searching = false
            return
        }
        searching = true
        searchTask = Task { [weak self, searchWorker, entries = buffer.entries] in
            let ids = await searchWorker.match(search, in: entries)
            guard !Task.isCancelled else { return }
            self?.matchedIDs = ids
            self?.searching = false
        }
    }

    func copy(_ entry: Entry) { copy(entry, paste: false) }

    func copy(_ entry: Entry, paste: Bool) {
        // The row may have been redacted while the list was visible.
        guard enabled, !searching, let live = buffer.entries.first(where: { $0.id == entry.id }),
              write(live.content) else { return }
        let target = pasteTarget
        let stamp = observedChange
        dismiss()
        let copied = acceptsCopies ? buffer.insert(live.content, screenshotID: live.screenshotID) : live
        if let copied, case .image = copied.content {
            // A later redaction must replace our own pasteboard image even
            // while history is paused. Reuse the old row without re-inserting.
            currentImage = (copied.screenshotID ?? copied.id, observedChange)
        }
        if paste {
            let plainText = if case .text = live.content { true } else { false }
            pendingPaste = BasketPaste.afterDismissal(into: target, pasteboard: pasteboard, stamp: stamp,
                                                       plainText: plainText, feedback: onFeedback)
        } else {
            onFeedback?("已复制，可右键粘贴。")
        }
    }

    private func write(_ content: ClipboardContent, ifUnchanged stamp: Int? = nil) -> Bool {
        let objects: [NSPasteboardWriting]
        switch content {
        case .text(let value):
            objects = [value as NSString]
        case .files(let urls):
            objects = urls.map { $0 as NSURL }
        case let .image(data, identifier, _, _):
            let type = NSPasteboard.PasteboardType(identifier)
            let item = NSPasteboardItem()
            guard item.setData(data, forType: type) else {
                onFeedback?("无法写入剪贴板，请重试。")
                return false
            }
            if type != .tiff {
                item.setDataProvider(ClipboardTIFFProvider(data: data), forTypes: [.tiff])
            }
            objects = [item]
        }
        guard stamp == nil || pasteboard.changeCount == stamp else {
            onFeedback?("剪贴板已有新内容，未覆盖。")
            return false
        }
        currentImage = nil
        observedChange = pasteboard.clearContents()
        guard pasteboard.writeObjects(objects) else {
            onFeedback?("无法写入剪贴板，请重试。")
            return false
        }
        return true
    }

    func addToBasket(_ entry: Entry) {
        guard enabled, !searching, let onAddToBasket,
              let live = buffer.entries.first(where: { $0.id == entry.id }) else { return }
        dismiss()
        onAddToBasket(live)
    }

    func remove(_ entry: Entry) {
        buffer.remove(id: entry.id)
        if buffer.entries.isEmpty { confirmingClear = false }
    }

    func recentIDs(minutes: Int?, now: Date = Date()) -> Set<UUID> {
        let cutoff = minutes.map { now.addingTimeInterval(-Double($0) * 60) } ?? .distantPast
        return Set(buffer.entries.lazy.filter { $0.date >= cutoff }.map(\.id))
    }

    func removeHistory(ids: Set<UUID>) {
        // Only delete rows included in the confirmation, never a newer copy.
        var next = buffer
        for id in ids { next.remove(id: id) }
        buffer = next
        if buffer.entries.isEmpty { resetSearch() }
    }

    func clear() {
        buffer.clear()
        resetSearch()
        // Do not clear the system clipboard, or re-import a pending change.
        if enabled { observedChange = pasteboard.changeCount }
    }

    func shutdown() {
        setEnabled(false)
        dismiss()
    }

    private func resetSearch() {
        query = ""
        confirmingClear = false
    }

    // Size once per invocation, never while typing in the search field.
    var panelSize: CGSize {
        let count = buffer.entries.count
        let height: CGFloat = enabled && count > 0 ? 148 + 44 * CGFloat(count) : 296
        return CGSize(width: 432, height: min(448, max(236, height) + (needsPermission ? 42 : 0)))
    }

    func show() { show(at: nil) }

    func show(at origin: CGPoint?) {
        pendingPaste?.cancel()
        pendingPaste = nil
        if let panel {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        resetSearch()
        if enabled {
            checkPermission()
            recordChanges()
        }
        let point = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        guard let bounds = screen?.visibleFrame else { return }
        let frame = PalettePlacement.placement(near: point, avoiding: nil, size: panelSize,
                                               in: bounds, minimumHeight: 280)
        pasteTarget = pasteboard.name == .general ? BasketPaste.capture(at: origin) : nil
        let panel = ClipboardPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        panel.history = self
        panel.title = "剪贴板历史"
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.isRestorable = false
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let hosting = NSHostingView(rootView: ClipboardHistoryView(history: self))
        hosting.sizingOptions = []
        panel.contentView = hosting
        self.panel = panel
        // A nonactivating panel temporarily borrows keyboard focus. Ordering it
        // out returns the insertion point to its owner, including full-screen apps.
        panel.presentPalette(takingFocus: true)
    }

    func dismiss() {
        pendingPaste?.cancel()
        pendingPaste = nil
        pasteTarget = nil
        guard let current = panel else { return }
        panel = nil
        current.history = nil
        current.orderOut(nil)
        current.contentView = nil
        resetSearch()
    }
}

// A full-text search over 50 large copies must not delay the mouse event tap.
private actor ClipboardSearch {
    func match(_ query: String, in entries: [ClipboardHistoryBuffer.Entry]) -> Set<UUID> {
        var result: Set<UUID> = []
        for entry in entries {
            guard !Task.isCancelled else { break }
            if entry.content.matches(query) { result.insert(entry.id) }
        }
        return result
    }
}

private final class ClipboardPanel: NSPanel {
    weak var history: ClipboardHistory?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        history?.dismiss()
    }
}

private final class ClipboardTIFFProvider: NSObject, NSPasteboardItemDataProvider {
    private let data: Data
    init(data: Data) { self.data = data }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem,
                    provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == .tiff, let tiff = NSBitmapImageRep(data: data)?.tiffRepresentation else { return }
        item.setData(tiff, forType: type)
    }
}
