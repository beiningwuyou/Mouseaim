import AppKit
import SwiftUI

/// SwiftUI and the AppKit drag source share the same flipped document space.
struct PinOverviewLayout {
    let panelSize: CGSize
    let documentSize: CGSize
    private let columns: Int
    private let tile: CGSize
    private let gap: CGFloat = 10
    private let inset: CGFloat
    static let toolbarHeight: CGFloat = 40

    init(count: Int, available: CGSize) {
        let preferred = count <= 3 ? max(1, count) : min(5, (count + 1) / 2)
        inset = count <= 2 ? 8 : 12
        let preferredWidth: CGFloat = switch count {
        case ...1: 320
        case 2: 360
        default: max(400, CGFloat(preferred) * 166 + 16)
        }
        let width = min(available.width, preferredWidth)
        let inner = max(1, width - 2 * inset)
        columns = min(preferred, max(1, Int((inner + gap) / 124)))
        let cellWidth = floor((inner + gap) / CGFloat(columns)) - gap
        let maxHeight: CGFloat = count <= 1 ? 148 : (count == 2 ? 108 : 226)
        tile = CGSize(width: cellWidth, height: min(maxHeight, ceil(cellWidth * 0.68)))
        let rows = max(1, (count + columns - 1) / columns)
        let step = tile.height + gap
        documentSize = CGSize(width: width, height: 2 * inset + CGFloat(rows) * step - gap)
        let chrome = 2 * (Self.toolbarHeight + 1)
        let visible = 2 * inset + CGFloat(min(rows, 4)) * step - gap
        panelSize = CGSize(width: width, height: min(available.height, chrome + visible))
    }

    func frame(for index: Int) -> CGRect {
        CGRect(x: inset + CGFloat(index % columns) * (gap + tile.width),
               y: inset + CGFloat(index / columns) * (gap + tile.height),
               width: tile.width, height: tile.height)
    }

    func index(at point: CGPoint, count: Int) -> Int? {
        guard point.x >= inset, point.y >= inset else { return nil }
        let row = Int((point.y - inset) / (tile.height + gap))
        let column = Int((point.x - inset) / (tile.width + gap))
        let index = row * columns + column
        guard column < columns, index < count, frame(for: index).contains(point) else { return nil }
        return index
    }
}

struct PinOverviewView: View {
    @ObservedObject var overview: PinOverviewController
    let layout: PinOverviewLayout
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover: Int?
    private var compact: Bool { overview.items.count <= 2 }
    private var dividerOpacity: Double { contrast == .increased ? 1 : 0.46 }
    private var selecting: Bool { overview.selection != nil }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(dividerOpacity)
            if overview.items.isEmpty {
                ContentUnavailableView("暂无贴图", systemImage: "photo.on.rectangle",
                                       description: Text("截屏后点「贴图」放到桌面。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) { tiles }
                    .frame(maxHeight: .infinity)
                    .privacySensitive()
                    .disabled(overview.confirmingClose)
                    .allowsHitTesting(!overview.confirmingClose)
                Divider().opacity(dividerOpacity)
                Group {
                    if overview.confirmingClose { closeConfirmation }
                    else { actions }
                }
                .frame(height: PinOverviewLayout.toolbarHeight)
                .padding(.horizontal, compact ? 12 : 16)
            }
        }
        .environment(\.controlActiveState, .active)
        .frame(width: layout.panelSize.width, height: layout.panelSize.height)
        .panelSurface(radius: compact ? 18 : 22)
    }

    // Global controls always stay in the title bar. In particular the close-all
    // action must never look like it is scoped to the current selection.
    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 9) {
                Text("贴图总览").font(.headline).fixedSize()
                Text("共 \(overview.items.count) 张")
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .frame(height: 28)
            .overlay { PinOverviewHandle() }
            if !overview.items.isEmpty {
                let label = overview.items.count == 1 ? "关闭贴图" : "关闭全部贴图"
                Button(overview.draftCount > 0 ? label + "…" : label, action: overview.closeAll)
                    .font(.callout).buttonStyle(.borderless)
                    .disabled(overview.confirmingClose)
                    .help("关闭桌面上的全部 \(overview.items.count) 张贴图，保留存档和原件")
                Divider().frame(height: 15).opacity(dividerOpacity)
            }
            Button(action: overview.dismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3).symbolRenderingMode(.hierarchical)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .accessibilityLabel("关闭贴图总览")
            .help("返回桌面，保留贴图 (Esc)")
        }
        .frame(height: PinOverviewLayout.toolbarHeight)
        .padding(.leading, 16).padding(.trailing, 10)
    }

    private var closeConfirmation: some View {
        HStack(spacing: 8) {
            Text("丢弃 \(overview.draftCount) 张未存档贴图？").font(.callout)
            Spacer(minLength: 0)
            Button("取消", action: overview.cancelClose)
            Button(compact ? "丢弃并关闭" : "丢弃并全部关闭", role: .destructive, action: overview.closeAll)
        }
    }

    private var actions: some View {
        HStack(spacing: compact ? 8 : 12) {
            if let selection = overview.selection {
                if !overview.exportFailed || !compact {
                    Text("已选 \(selection.count) 张")
                        .font(.callout.weight(.medium)).monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: selection.count)
                }
                Button(selection.count == overview.items.count ? "取消全选" : "全选", action: overview.toggleAll)
                    .font(.callout).buttonStyle(.borderless)
            } else if !overview.exportFailed {
                Text("点按编辑，拖动分享").font(.callout).foregroundStyle(.secondary)
            }
            if overview.exportFailed {
                Text(compact ? "导出失败" : "导出失败，请重试。").font(.callout).foregroundStyle(.red)
            }
            Spacer(minLength: 0)
            Button(selecting ? "退出多选" : "多选", action: overview.switchMode)
                .font(.callout).buttonStyle(.borderless)
            if let selection = overview.selection {
                Button("分享", systemImage: "square.and.arrow.up", action: overview.share)
                    .buttonStyle(.borderedProminent)
                    .disabled(selection.isEmpty)
                    .accessibilityLabel("分享所选 \(selection.count) 张贴图")
                    .background(PinShareAnchor(overview: overview))
            }
        }
        .lineLimit(1)
    }

    private var tiles: some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(overview.items.enumerated()), id: \.element.id) { index, item in
                let frame = layout.frame(for: index)
                let order = overview.selection?.firstIndex(of: item.id).map { $0 + 1 }
                PinOverviewTile(item: item, order: order, selecting: selecting, hovering: hover == index)
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("第 \(index + 1) 张贴图")
                    .accessibilityValue(order.map { "已选，第 \($0) 项" } ?? "")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { overview.click(item.id) }
                    .accessibilityAction(named: "编辑") { overview.edit(item.id) }
            }
            PinOverviewSurface(overview: overview, layout: layout)
                .frame(width: layout.documentSize.width, height: layout.documentSize.height)
            if let rect = overview.marquee {
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color.accentColor.opacity(0.14))
                    .strokeBorder(Color.accentColor, lineWidth: 1)
                    .frame(width: rect.width, height: rect.height)
                    .position(x: rect.midX, y: rect.midY)
                    .allowsHitTesting(false)
            } else if selecting {
                ForEach(Array(overview.items.enumerated()), id: \.element.id) { index, item in
                    if hover == index {
                        let frame = layout.frame(for: index)
                        Button { overview.edit(item.id) } label: {
                            Image(systemName: "pencil.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.primary, .background)
                                .font(.system(size: 19))
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                                .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
                        }
                        .buttonStyle(.plain)
                        .help("编辑后保留已选顺序")
                        .accessibilityLabel("编辑第 \(index + 1) 张贴图")
                        .position(x: frame.maxX - 14, y: frame.minY + 14)
                    }
                }
            }
        }
        .frame(width: layout.documentSize.width, height: layout.documentSize.height)
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hover = layout.index(at: point, count: overview.items.count)
            case .ended: hover = nil
            }
        }
    }
}

private struct PinOverviewTile: View {
    let item: PinOverviewController.Item
    let order: Int?
    let selecting: Bool
    let hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(decorative: item.image, scale: 1)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
            .padding(3)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) {
                if item.draft {
                    Label("待完成", systemImage: "lock.fill")
                        .font(.caption2).padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.regularMaterial, in: Capsule()).padding(6)
                }
            }
            .background {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(order != nil ? Color.accentColor.opacity(0.12) : .primary.opacity(hovering ? 0.08 : 0))
            }
            .overlay {
                if order != nil {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .overlay(alignment: .topLeading) {
                if selecting {
                    Circle()
                        .fill(order == nil ? Color.black.opacity(0.23) : Color.accentColor)
                        .strokeBorder(.white, lineWidth: 1.25)
                        .frame(width: 21, height: 21)
                        .overlay {
                            if let order {
                                Text("\(order)").font(.caption2.weight(.semibold))
                                    .monospacedDigit().foregroundStyle(.white).minimumScaleFactor(0.65)
                            }
                        }
                        .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                        .padding(5)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: order)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: selecting)
    }
}

private struct PinOverviewHandle: NSViewRepresentable {
    final class Handle: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}
}

private struct PinShareAnchor: NSViewRepresentable {
    let overview: PinOverviewController
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { overview.shareAnchor = view }
}

private struct PinOverviewSurface: NSViewRepresentable {
    let overview: PinOverviewController
    let layout: PinOverviewLayout

    func makeNSView(context: Context) -> PinOverviewDragSource { PinOverviewDragSource() }
    func updateNSView(_ view: PinOverviewDragSource, context: Context) {
        overview.dragSurface = view
        view.overview = overview
        view.grid = layout
    }
}

final class PinOverviewDragSource: NSView, NSDraggingSource {
    weak var overview: PinOverviewController?
    var grid: PinOverviewLayout?
    private struct Press {
        let event: NSEvent
        let start: CGPoint
        let id: UUID?
        let order: PinOverviewSelection
    }
    private var press: Press?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let overview, let grid else { return }
        let start = convert(event.locationInWindow, from: nil)
        let index = grid.index(at: start, count: overview.items.count)
        press = Press(event: event, start: start, id: index.map { overview.items[$0].id }, order: overview.order)
    }

    override func mouseUp(with event: NSEvent) {
        guard let press, let overview, let grid else { return }
        self.press = nil
        if overview.marquee != nil {
            overview.updateMarquee(nil, origin: press.order, layout: grid)
        } else if let id = press.id {
            overview.click(id)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, let overview, let grid else { return }
        let current = convert(event.locationInWindow, from: nil)
        let delta = CGPoint(x: current.x - press.start.x, y: current.y - press.start.y)
        guard overview.marquee != nil || hypot(delta.x, delta.y) >= 4 else { return }
        let group = press.id.map { press.order.dragGroup(for: $0) } ?? []
        if !group.isEmpty {
            self.press = nil
            guard let drags = draggingItems(for: group, at: press.start) else { return }
            let session = beginDraggingSession(with: drags, event: press.event, source: self)
            session.draggingFormation = .pile
        } else {
            autoscroll(with: event)
            let end = convert(event.locationInWindow, from: nil)
            let rect = CGRect(x: min(press.start.x, end.x), y: min(press.start.y, end.y),
                              width: max(1, abs(end.x - press.start.x)), height: max(1, abs(end.y - press.start.y)))
            overview.updateMarquee(rect, origin: press.order, layout: grid)
        }
    }

    /// One file URL per writer; the small drag image is the current flattened
    /// image, never an earlier version or a second clipboard representation.
    func draggingItems(for ids: [UUID], at point: CGPoint) -> [NSDraggingItem]? {
        guard let overview else { return nil }
        let images = Dictionary(uniqueKeysWithValues: overview.items.map { ($0.id, $0.image) })
        guard let urls = overview.export(ids) else { return nil }
        var result: [NSDraggingItem] = []
        for (id, url) in zip(ids, urls) {
            guard let image = images[id] else { return nil }
            let scale = min(84 / CGFloat(image.width), 66 / CGFloat(image.height))
            let size = CGSize(width: max(1, CGFloat(image.width) * scale), height: max(1, CGFloat(image.height) * scale))
            let frame = CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height)
            let drag = NSDraggingItem(pasteboardWriter: url as NSURL)
            drag.setDraggingFrame(frame, contents: NSImage(cgImage: image, size: size))
            result.append(drag)
        }
        return result
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
