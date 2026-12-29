import AppKit
import MacMouseCore
import SwiftUI

/// One passive preview per basket, including while a previous thumbnail
/// generator is still finishing. Never change the front app or its selection.
@MainActor
final class BasketHoverPreview {
    private let delay: Duration
    private var pending: Task<Void, Never>?
    private var current: FileBasket.Item?
    private var panel: NSPanel?

    init(delay: Duration = .milliseconds(300)) { self.delay = delay }

    func schedule(for item: FileBasket.Item, load: @escaping @MainActor @Sendable () async -> BasketPreviewContent,
                  present: @escaping (BasketPreviewContent) -> Void) {
        dismiss()
        current = item
        pending = Task { [weak self, delay] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard self?.current == item, !Task.isCancelled else { return }
            let content = await load()
            guard self?.current == item, !Task.isCancelled else { return }
            present(content)
        }
    }

    func dismiss(_ item: FileBasket.Item? = nil) {
        if let item, item != current { return }
        pending?.cancel()
        pending = nil
        current = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            panel.contentView = nil
            self.panel = nil
        }
    }

    func show(_ content: BasketPreviewContent, title: String, from source: NSView,
              at pointer: CGPoint = NSEvent.mouseLocation) {
        guard let parent = source.window, parent.isVisible, parent.attachedSheet == nil,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) })
                 ?? parent.screen else { return }
        let anchor = parent.convertToScreen(source.convert(source.visibleRect, to: nil))
        guard anchor.contains(pointer) else { return }
        let card = NSHostingView(rootView: BasketPreviewCard(content: content, title: title))
        let frame = Self.frame(size: card.fittingSize, beside: anchor, basket: parent.frame,
                               in: screen.visibleFrame.insetBy(dx: 8, dy: 8))
        guard !frame.contains(pointer) else { return }
        let panel = PreviewPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = parent.level
        panel.isRestorable = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.hasShadow = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
        card.sizingOptions = []
        panel.contentView = card
        self.panel = panel
        parent.addChildWindow(panel, ordered: .above)
        panel.orderFrontRegardless()
    }

    static func frame(size: CGSize, beside anchor: CGRect, basket: CGRect, in bounds: CGRect) -> CGRect {
        let width = min(ceil(size.width), bounds.width), height = min(ceil(size.height), bounds.height)
        let gap: CGFloat = 10
        let x = anchor.midX - width / 2, y = anchor.midY - height / 2
        let origins = [CGPoint(x: basket.maxX + gap, y: y), CGPoint(x: basket.minX - width - gap, y: y),
                       CGPoint(x: x, y: basket.maxY + gap), CGPoint(x: x, y: basket.minY - height - gap)]
        let options = origins.map {
            CGRect(x: min(max($0.x.rounded(), bounds.minX), bounds.maxX - width),
                   y: min(max($0.y.rounded(), bounds.minY), bounds.maxY - height), width: width, height: height)
        }
        func score(_ rect: CGRect) -> CGFloat {
            let overlap = rect.intersection(basket)
            let penalty = rect.intersects(anchor) ? bounds.width * bounds.height : 0
            return penalty + overlap.width * overlap.height + abs(rect.midX - anchor.midX) / bounds.width
        }
        let clear = options.filter { !$0.intersects(basket.insetBy(dx: -gap + 1, dy: -gap + 1)) }
        if let side = clear.first(where: { $0.maxX <= basket.minX || $0.minX >= basket.maxX }) {
            if let left = clear.last(where: { $0.maxX <= basket.minX }), anchor.midX < basket.midX { return left }
            return side
        }
        return clear.first ?? options.min { score($0) < score($1) } ?? options[0]
    }
}

private final class PreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct BasketPreviewCard: View {
    let content: BasketPreviewContent
    let title: String

    var body: some View {
        Group {
            switch content {
            case .image(let image):
                let ratio = CGFloat(image.width) / CGFloat(image.height)
                let width = min(380, 364 * ratio)
                VStack(spacing: 9) {
                    Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFit()
                        .frame(width: width, height: width / ratio)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Text(verbatim: title).font(.callout).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).padding(.bottom, 3)
                }
                .frame(width: max(176, width)).padding(8)
            case .text(let text, let truncated):
                VStack(alignment: .leading, spacing: 10) {
                    Label(title, systemImage: "text.quote")
                        .font(.headline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: text + (truncated ? "…" : ""))
                        .font(.body).lineSpacing(4).lineLimit(13).fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 318, alignment: .leading).padding(16)
            case .file(let detail):
                summary(detail, icon: detail == "文件夹" ? "folder" : "doc")
            case .unavailable:
                summary("暂时无法预览此项目", icon: "doc.badge.ellipsis")
            }
        }
        .privacySensitive()
        .panelSurface(radius: 17)
        .fixedSize()
    }

    private func summary(_ detail: String, icon: String) -> some View {
        HStack(spacing: 13) {
            Image(systemName: icon).font(.largeTitle).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: title).font(.headline).lineLimit(2).truncationMode(.middle)
                Text(verbatim: detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .frame(width: 270).padding(16)
    }
}
