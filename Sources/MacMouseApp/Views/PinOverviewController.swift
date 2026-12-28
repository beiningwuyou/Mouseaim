import AppKit
import SwiftUI

/// Presentation order and selection order are independent. Returning from the
/// editor can replace the pixels of any item without changing its position.
struct PinOverviewSelection: Equatable {
    let ids: [UUID]
    private(set) var chosen: [UUID]?

    init(ids: [UUID], selection: [UUID]?) {
        self.ids = ids
        let valid = Set(ids)
        var seen = Set<UUID>()
        chosen = selection?.filter { valid.contains($0) && seen.insert($0).inserted }
    }

    mutating func toggle(_ id: UUID) {
        guard ids.contains(id), var updated = chosen else { return }
        if let index = updated.firstIndex(of: id) {
            updated.remove(at: index)
        } else {
            updated.append(id)
        }
        chosen = updated
    }

    mutating func toggleAll() {
        if chosen?.count == ids.count {
            chosen = []
        } else {
            add(ids)
        }
    }

    mutating func add(_ hits: [UUID]) {
        var remaining = Set(hits)
        remaining.subtract(chosen ?? [])
        chosen = (chosen ?? []) + ids.filter { remaining.contains($0) }
    }

    func dragGroup(for id: UUID) -> [UUID] {
        guard ids.contains(id) else { return [] }
        guard let chosen else { return [id] }
        // A drag on an unselected tile starts a marquee. Never send the
        // previous selection when the pointer started on a different image.
        return chosen.contains(id) ? chosen : []
    }
}

@MainActor
final class PinOverviewController: ObservableObject {
    struct Item: Identifiable {
        let id: UUID
        let image: CGImage
        var draft = false
    }

    private let onEdit: (UUID) -> Void
    private let onExport: ([UUID]) -> [URL]?
    private let onDismiss: () -> Void
    private let onCloseAll: () -> Void
    @Published private(set) var confirmingClose = false
    var draftCount: Int { items.filter(\.draft).count }

    func closeAll() {
        guard !items.isEmpty else { return }
        if draftCount > 0, !confirmingClose {
            confirmingClose = true
            return
        }
        confirmingClose = false
        onCloseAll()
    }

    func cancelClose() { confirmingClose = false }

    private var panel: PinOverviewPanel?
    private var initialOrigin: CGPoint?
    private var movedFrame: CGRect?
    private var picker: NSSharingServicePicker?
    weak var shareAnchor: NSView?
    weak var dragSurface: PinOverviewDragSource?
    private(set) var items: [Item] = []
    @Published private(set) var order = PinOverviewSelection(ids: [], selection: nil)
    @Published private(set) var exportFailed = false
    @Published private(set) var marquee: CGRect?
    var selection: [UUID]? { order.chosen }

    init(onEdit: @escaping (UUID) -> Void, onExport: @escaping ([UUID]) -> [URL]?,
         onDismiss: @escaping () -> Void, onCloseAll: @escaping () -> Void = {}) {
        self.onCloseAll = onCloseAll
        self.onEdit = onEdit
        self.onExport = onExport
        self.onDismiss = onDismiss
    }

    func show(items: [Item], selection: [UUID]?, at point: CGPoint) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
        hide()
        prepare(items: items, selection: selection)
        let visible = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let layout = PinOverviewLayout(count: self.items.count, available: visible.size)
        let size = layout.panelSize
        let centered = CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                              width: size.width, height: size.height)
        let anchor = movedFrame.flatMap { screen.frame.intersects($0) ? $0 : nil } ?? centered
        let frame = BasketPlacement.resized(anchor, to: size, in: visible)
        initialOrigin = frame.origin
        let panel = PinOverviewPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.title = "贴图总览"
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.animationBehavior = .none
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle]
        panel.overview = self
        let view = PinOverviewHost(rootView: PinOverviewView(overview: self, layout: layout))
        view.sizingOptions = []
        view.wantsLayer = true
        view.layer?.cornerRadius = self.items.count <= 2 ? 18 : 22
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        view.frame = CGRect(origin: .zero, size: size)
        panel.contentView = view
        self.panel = panel
        panel.presentPalette()
    }

    func contains(_ point: CGPoint) -> Bool {
        guard let panel, panel.isVisible else { return false }
        return panel.frame.contains(point)
    }

    func pinsAtPoint(_ point: CGPoint, window: Int) -> [UUID]? {
        guard !confirmingClose, contains(point), let panel, let surface = dragSurface, let grid = surface.grid,
              (window > 0 ? window : NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)) == panel.windowNumber
        else { return nil }
        let local = surface.convert(panel.convertPoint(fromScreen: point), from: nil)
        guard surface.visibleRect.contains(local),
              let index = grid.index(at: local, count: items.count) else { return nil }
        let id = items[index].id
        if let selection, selection.contains(id) { return selection }
        return [id]
    }

    func hide() {
        // Only an explicit title-bar drag overrides the usual pointer anchor.
        // Preserve that position when an edit returns to a differently sized grid.
        if let panel, let initialOrigin, panel.frame.origin != initialOrigin {
            movedFrame = panel.frame
        }
        initialOrigin = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        picker = nil
        shareAnchor = nil
        dragSurface = nil
        items = []
        confirmingClose = false
        marquee = nil
        exportFailed = false
        // Keep only the selection IDs while the user edits one of the images.
    }

    func dismiss() {
        guard panel != nil else { return }
        hide()
        onDismiss()
    }

    func prepare(items: [Item], selection: [UUID]?) {
        confirmingClose = false
        var seen = Set<UUID>()
        self.items = items.filter { seen.insert($0.id).inserted }
        order = PinOverviewSelection(ids: self.items.map(\.id), selection: selection)
    }

    func switchMode() {
        order = PinOverviewSelection(ids: order.ids, selection: selection == nil ? [] : nil)
        exportFailed = false
    }

    func toggleAll() {
        order.toggleAll()
        exportFailed = false
    }

    func click(_ id: UUID) {
        if selection == nil {
            edit(id)
        } else {
            order.toggle(id)
            exportFailed = false
        }
    }

    func edit(_ id: UUID) {
        guard items.contains(where: { $0.id == id }) else { return }
        onEdit(id)
    }

    func updateMarquee(_ rect: CGRect?, origin: PinOverviewSelection, layout: PinOverviewLayout) {
        marquee = rect
        guard let rect, order.ids == origin.ids else { return }
        var result = origin
        result.add(origin.ids.enumerated().compactMap { index, id in
            rect.intersects(layout.frame(for: index)) ? id : nil
        })
        if order != result {
            order = result
            exportFailed = false
        }
    }

    func export(_ ids: [UUID]) -> [URL]? {
        guard !ids.isEmpty, Set(ids).count == ids.count,
              Set(ids).isSubset(of: Set(items.map(\.id))) else { return nil }
        guard let urls = onExport(ids), urls.count == ids.count, urls.allSatisfy(\.isFileURL),
              Set(urls).count == urls.count else {
            exportFailed = true
            return nil
        }
        exportFailed = false
        return urls
    }

    func share() {
        guard let shareAnchor, shareAnchor.window != nil, let selection,
              let urls = export(selection) else { return }
        let picker = NSSharingServicePicker(items: urls)
        self.picker = picker
        picker.show(relativeTo: shareAnchor.bounds, of: shareAnchor, preferredEdge: .minY)
    }

    /// Render a separate offscreen copy, without disturbing a live selection.
    func previewImage(items: [Item], selection: [UUID]?) -> NSImage? {
        let preview = PinOverviewController(onEdit: { _ in }, onExport: { _ in nil }, onDismiss: {})
        preview.prepare(items: items, selection: selection)
        let layout = PinOverviewLayout(count: preview.items.count, available: CGSize(width: 1000, height: 700))
        let rect = CGRect(origin: .zero, size: layout.panelSize)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        let host = NSHostingView(rootView: PinOverviewView(overview: preview, layout: layout))
        host.sizingOptions = []
        host.frame = rect
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = NSImage(size: rect.size)
        image.addRepresentation(rep)
        return image
    }
}

private final class PinOverviewHost: NSHostingView<PinOverviewView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class PinOverviewPanel: NSPanel {
    weak var overview: PinOverviewController?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown {
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if (modifiers.isEmpty && event.keyCode == 53)
                || (modifiers == .command && event.charactersIgnoringModifiers == "w") {
                overview?.dismiss()
                return
            }
        }
        super.sendEvent(event)
    }
}
