import AppKit
import MacMouseCore
import SwiftUI

struct BasketCollectionBar: View {
    @ObservedObject var basket: FileBasketController

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .overlay { BasketTitleHandle() }
                .help("移动迷你栏")
            Button(action: basket.show) {
                HStack(spacing: 6) {
                    if basket.isBusy || basket.readingText {
                        ProgressView().controlSize(.small)
                        Text("准备中")
                    } else if basket.isError {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("请检查")
                    } else {
                        Image(systemName: "tray.full").foregroundStyle(.secondary)
                        Text(basket.scopeLabel).monospacedDigit()
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 106, height: 28, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(basket.message.isEmpty ? "展开中转站" : basket.message)
            Divider().frame(height: 16).opacity(0.55)
            BasketOutputActions(basket: basket, compact: true)
            Button(action: basket.hide) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3).symbolRenderingMode(.hierarchical)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .accessibilityLabel("隐藏迷你栏").help("隐藏并保留已收集的项目")
        }
        .environment(\.controlActiveState, .active)
        .padding(.horizontal, 8).padding(.vertical, 7)
        .panelSurface(radius: 21)
        .fixedSize()
    }
}

private struct BasketShareAnchor: NSViewRepresentable {
    let basket: FileBasketController
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) { basket.shareAnchor = view }
}

/// Both presentations name the default output before the user copies.
private struct BasketOutputActions: View {
    @ObservedObject var basket: FileBasketController
    var compact = false
    var requestClear: (() -> Void)?
    private var busy: Bool { basket.collecting || basket.readingText }
    private var scope: String { basket.selection.isEmpty ? basket.scopeLabel : "选中的 \(basket.selection.count) 项" }

    var body: some View {
        let isText = basket.copiesExcerpts
        let copyTitle = isText ? "复制文本" : "复制文件"
        HStack(spacing: compact ? 8 : 14) {
            Button(action: basket.share) {
                Group {
                    if compact { Image(systemName: "square.and.arrow.up") }
                    else { Label("分享", systemImage: "square.and.arrow.up") }
                }
                .frame(minWidth: 28, minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(BasketShareAnchor(basket: basket))
            .accessibilityLabel("分享\(scope)")
            .help("分享\(scope)，文件夹会自动压缩为 ZIP")
            .disabled(basket.isBusy || basket.readingText)

            Menu {
                if isText {
                    Button("复制文本", systemImage: "text.alignleft", action: basket.copyAll)
                }
                Button(isText ? "复制为 TXT 文件" : "复制文件", systemImage: "doc.on.doc", action: basket.copyFiles)
                Button("复制路径", systemImage: "link") { basket.copyPaths() }
                Button("复制文件名", systemImage: "character.cursor.ibeam") { basket.copyNames() }
                if !isText {
                    Button("复制文本内容", systemImage: "text.alignleft", action: basket.copyTextContents)
                }
            } label: {
                Label(basket.copiedKind == nil ? copyTitle : "已复制",
                      systemImage: basket.copiedKind == nil ? (isText ? "text.alignleft" : "doc.on.doc") : "checkmark")
                    .frame(width: 78, height: 28)
            } primaryAction: {
                basket.copyAll()
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(isText ? "按收集顺序复制\(scope)正文，段落之间空一行" : "复制\(scope)文件，点箭头复制路径、文件名或文本")
            .accessibilityLabel("复制\(scope)\(isText ? "正文" : "文件")或选择复制格式")
            .disabled(busy)

            if let requestClear {
                Menu {
                    Group {
                        Button("复制到…", systemImage: "folder.badge.plus") { basket.transfer(move: false) }
                        Button("移动到…", systemImage: "folder") { basket.transfer(move: true) }
                        Button("压缩…", systemImage: "archivebox", action: basket.archive)
                            .disabled(basket.archiving)
                    }
                    .disabled(busy)
                    Divider()
                    if (compact || !basket.selection.isEmpty) && basket.selection.count < basket.contents.items.count {
                        Button("全选", action: basket.selectAll)
                    }
                    if compact && !basket.selection.isEmpty {
                        Button("取消选择", action: basket.clearSelection)
                    }
                    Button("清空全部 \(basket.contents.items.count) 项…", role: .destructive, action: requestClear)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .fixedSize().accessibilityLabel("更多操作").help("复制到、移动到、压缩或清空")
                Spacer(minLength: 0)
            }

            if basket.onPasteRequest != nil {
                Button {
                    if basket.requiresRecopy { basket.recopy() }
                    else { basket.pasteAll() }
                } label: {
                    Text(basket.requiresRecopy ? "重新复制\(basket.pasteKind.rawValue)" : basket.pasteLabel)
                        .frame(width: compact ? 88 : 94)
                }
                .buttonStyle(.borderedProminent)
                .help(basket.pasteHelp)
                .disabled(busy)
            }
        }
        .lineLimit(1)
        .disabled(basket.contents.items.isEmpty)
    }
}

struct FileBasketView: View {
    @ObservedObject var basket: FileBasketController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var confirmingClear = false
    private var small: Bool { basket.contents.items.count <= 2 }
    private var dividerOpacity: Double { contrast == .increased ? 1 : 0.46 }
    private var empty: Bool { basket.contents.items.isEmpty }
    private var recent: ScreenshotBatchAction? { basket.collecting ? nil : basket.recentScreenshots }
    private var scope: String {
        guard recent != nil else { return basket.scopeLabel }
        let count = basket.contents.items.count
        return basket.selection.isEmpty ? "\(count) 项" : "\(basket.selection.count)/\(count)"
    }

    var body: some View {
        if let picker = basket.screenshotPicker, let batch = basket.recentScreenshots {
            RecentScreenshotPicker(basket: basket, batch: batch, picker: picker)
        } else {
            contents
        }
    }

    private var contents: some View {
        VStack(spacing: 0) {
            if confirmingClear {
                clearConfirmation.padding(.horizontal, 14).padding(.vertical, 8)
            } else {
                header.padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 8)
            }
            Divider().opacity(dividerOpacity)
            Group {
                if empty { emptyView } else { grid }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if basket.targeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.opacity(0.08))
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .padding(5).allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: basket.targeted)
            .disabled(confirmingClear)
            .allowsHitTesting(!confirmingClear)
            if !empty {
                Divider().opacity(dividerOpacity)
                BasketOutputActions(basket: basket, compact: small, requestClear: { confirmingClear = true })
                    .padding(.horizontal, small ? 12 : 16).padding(.top, 8)
                    .disabled(confirmingClear)
            }
            status
        }
        .padding(.bottom, 10)
        .onChange(of: basket.contents.items) { confirmingClear = false }
        .onChange(of: basket.collecting) { confirmingClear = false }
        .environment(\.controlActiveState, .active)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelSurface(radius: small ? 18 : 22)
    }

    private var grid: some View {
        let folders = basket.contents.sourceLabels
        let previews = basket.textPreviews
        let layout = BasketGrid(itemCount: basket.contents.items.count)
        return GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: layout.columns, spacing: BasketGrid.gap) {
                        ForEach(basket.contents.items) { item in
                            BasketTile(item: item, thumbnail: basket.thumbnails[item], preview: previews[item], folder: folders[item.id],
                                       selected: basket.selection.contains(item.id), basket: basket, layout: layout)
                        }
                    }
                    .padding(.horizontal, BasketGrid.inset)
                    .padding(.vertical, layout.verticalInset(in: viewport.size.height))
                    .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
                    .background { BasketMarqueeSurface(basket: basket) }
                }
                .onChange(of: basket.contents.items.count) { previous, current in
                    if current > previous, let latest = basket.contents.items.last {
                        proxy.scrollTo(latest.id, anchor: .bottom)
                    }
                }
            }
            .privacySensitive()
        }
    }

    private var clearConfirmation: some View {
        HStack(spacing: 8) {
            Text(empty ? "停止收集？" : (small ? "清空全部 \(basket.contents.items.count) 项？" : "清空全部 \(basket.contents.items.count) 项？原文件会保留。"))
                .font(.callout)
            Spacer(minLength: 0)
            Button("取消") { confirmingClear = false }
            Button(empty ? "停止收集" : "清空全部", role: .destructive) {
                confirmingClear = false
                basket.clear()
            }
        }
        .frame(height: 28)
    }

    private var header: some View {
        HStack(spacing: 6) {
            HStack(spacing: 9) {
                Text("中转站").font(.headline).fixedSize()
                if !empty {
                    Text(scope)
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .accessibilityLabel(basket.scopeLabel).help(basket.scopeLabel)
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: basket.selection.count)
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
                Spacer(minLength: 0)
            }
            .frame(height: 28)
            .overlay { BasketTitleHandle() }
            if !empty {
                if let batch = recent {
                    Button("最近截图 \(batch.count)", systemImage: "photo.stack", action: basket.showRecentScreenshots)
                        .buttonStyle(.bordered).controlSize(.small).fixedSize()
                        .accessibilityLabel("预览并多选最近 \(batch.count) 张截图").help("预览与多选最近截图")
                }
                if !small {
                    Button(basket.selection.isEmpty ? "全选" : "取消选择") {
                        if basket.selection.isEmpty { basket.selectAll() } else { basket.clearSelection() }
                    }
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 32, minHeight: 28)
                }
                Menu {
                    Button("选择文件或文件夹…", systemImage: "folder", action: basket.chooseFiles)
                    Button("从剪贴板添加", systemImage: "doc.on.clipboard", action: basket.addFromClipboard)
                    if let batch = recent {
                        Divider()
                        Button("预览与多选最近截图…", systemImage: "square.grid.2x2", action: basket.showRecentScreenshots)
                        Button(batch.title, systemImage: "photo.stack", action: batch.add)
                        Button("忽略这组截图", action: batch.dismiss)
                    }
                } label: {
                    Image(systemName: "plus").frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("添加文件或读取剪贴板").accessibilityLabel("添加项目")
            } else if basket.collecting {
                Button("取消收集…") { confirmingClear = true }
            }
            if !empty || basket.collecting {
                Divider().frame(height: 15).opacity(dividerOpacity)
                Button(action: basket.collapse) {
                    Image(systemName: "chevron.down").frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("收起为迷你栏").help("收起为迷你栏")
            }
            Button(action: basket.hide) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3).symbolRenderingMode(.hierarchical)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .foregroundStyle(.secondary)
            .accessibilityLabel("隐藏中转站")
            .help("隐藏并保留已收集的项目")
        }
        .buttonStyle(.plain)
        .frame(height: 28)
    }

    private var emptyView: some View {
        VStack(spacing: 12) {
            if let batch = recent, !basket.targeted {
                HStack {
                    Label("最近截图", systemImage: "photo.stack").font(.headline)
                    Text("\(batch.count) 张").foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Button("忽略", action: batch.dismiss)
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help("忽略这组截图，保留本地存档")
                }
                .padding(.horizontal, 20)
                HStack(spacing: 10) {
                    Button("预览与多选", systemImage: "checkmark.circle", action: basket.showRecentScreenshots)
                        .buttonStyle(.borderedProminent)
                    Button("全部加入", action: batch.add).help(batch.title)
                }
                Divider().padding(.horizontal, 17)
            } else {
                Image(systemName: "tray.and.arrow.down")
                    .font(.system(size: 34, weight: .medium))
                    .foregroundStyle(basket.targeted ? Color.accentColor : Color.secondary)
                Text(basket.targeted ? "松开以添加" : "将文件拖到这里").font(.headline)
            }
            HStack(spacing: 10) {
                if recent == nil {
                    Button("选择文件…", action: basket.chooseFiles).buttonStyle(.borderedProminent)
                } else {
                    Button("选择文件…", action: basket.chooseFiles)
                }
                Button("从剪贴板添加", action: basket.addFromClipboard)
                    .help("支持文件、图片和文本")
            }
        }
    }

    @ViewBuilder private var status: some View {
        if basket.archiving || basket.collecting || basket.readingText {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(basket.readingText ? "正在读取文本…" : (basket.archiving ? "正在压缩文件…" : "正在收集…"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            .padding(.top, 5)
        } else if !basket.message.isEmpty || basket.requiresRecopy {
            let message = basket.message.isEmpty ? basket.pasteHelp : basket.message
            Text(verbatim: message)
                .font(.callout)
                .foregroundStyle(basket.isError ? Color.red : Color.secondary)
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 12).padding(.top, 5)
                .help(message)
        }
    }
}

/// The grid and the native marquee share document coordinates even when
/// LazyVGrid has discarded rows above the visible scroll area.
struct BasketGrid {
    let itemCount: Int
    static let thumbnailWidth: CGFloat = 84
    static let gap: CGFloat = 8
    static let inset: CGFloat = 10
    private var columnCount: Int { min(4, max(1, itemCount)) }
    private var rowCount: Int { max(1, (itemCount + columnCount - 1) / columnCount) }
    var height: CGFloat { itemCount == 1 ? 64 : 92 }
    var columns: [GridItem] { Array(repeating: GridItem(.flexible(), spacing: Self.gap), count: columnCount) }

    /// Leave room for a status line so the panel never jumps after copying.
    static func panelSize(for count: Int) -> CGSize {
        switch count {
        case ...0: CGSize(width: 320, height: 198)
        case 1: CGSize(width: 324, height: 200)
        case 2: CGSize(width: 340, height: 228)
        case 3: CGSize(width: 380, height: 228)
        case 4: CGSize(width: 436, height: 228)
        default: CGSize(width: 436, height: 332)
        }
    }

    func verticalInset(in height: CGFloat) -> CGFloat {
        let content = CGFloat(rowCount) * (self.height + Self.gap) - Self.gap
        return max(Self.inset, floor((height - content) / 2))
    }

    func frame(_ index: Int, in size: CGSize) -> CGRect {
        let itemWidth = (size.width - 2 * Self.inset - CGFloat(columnCount - 1) * Self.gap) / CGFloat(columnCount)
        return CGRect(x: Self.inset + CGFloat(index % columnCount) * (itemWidth + Self.gap),
                      y: verticalInset(in: size.height) + CGFloat(index / columnCount) * (height + Self.gap),
                      width: itemWidth, height: height)
    }
}

private struct BasketMarqueeSurface: NSViewRepresentable {
    let basket: FileBasketController

    func makeNSView(context: Context) -> BasketMarqueeView { BasketMarqueeView() }
    func updateNSView(_ view: BasketMarqueeView, context: Context) { view.basket = basket }
}

/// Only the gaps start a marquee. Tiles keep their own click, menu and drag handlers.
final class BasketMarqueeView: NSView {
    weak var basket: FileBasketController?
    private var origin: (point: CGPoint, items: [FileBasket.Item], selection: Set<String>)?
    private var marquee: CGRect? { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let basket else { return }
        marquee = nil
        origin = (convert(event.locationInWindow, from: nil), basket.contents.items, basket.selection)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin, let basket, basket.contents.items == origin.items else { return }
        autoscroll(with: event)
        let end = convert(event.locationInWindow, from: nil)
        let dx = end.x - origin.point.x, dy = end.y - origin.point.y
        guard marquee != nil || hypot(dx, dy) > 3 else { return }
        let rect = CGRect(x: min(origin.point.x, end.x), y: min(origin.point.y, end.y),
                          width: max(1, abs(dx)), height: max(1, abs(dy)))
        marquee = rect
        var ids = origin.selection
        let grid = BasketGrid(itemCount: origin.items.count)
        for (index, item) in origin.items.enumerated() where rect.intersects(grid.frame(index, in: bounds.size)) {
            ids.insert(item.id)
        }
        if ids != basket.selection { basket.setSelection(ids) }
    }

    override func mouseUp(with event: NSEvent) {
        defer { origin = nil; marquee = nil }
        if let origin, let basket, marquee == nil, basket.contents.items == origin.items {
            basket.clearSelection()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let marquee else { return }
        let path = NSBezierPath(roundedRect: marquee, xRadius: 3, yRadius: 3)
        NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
        path.fill()
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}

private struct BasketTile: View {
    let item: FileBasket.Item
    let thumbnail: NSImage?
    let preview: String?
    let folder: String?
    let selected: Bool
    let basket: FileBasketController
    let layout: BasketGrid
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false
    @FocusState private var removeFocused: Bool

    var body: some View {
        let temporary = basket.isTemporary(item)
        let single = layout.itemCount == 1
        let stack = single ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: folder == nil ? 5 : 2))
        stack {
            if let preview {
                Image(systemName: "text.quote")
                    .font(.title3).foregroundStyle(.tint)
                Text(verbatim: preview)
                    .font(single ? .body : .callout).lineLimit(3).multilineTextAlignment(single ? .leading : .center)
                    .truncationMode(.tail)
            } else {
                Image(nsImage: thumbnail ?? NSWorkspace.shared.icon(forFile: item.url.path))
                    .resizable().interpolation(.high).scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay {
                        if thumbnail != nil {
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
                        }
                    }
                    .frame(width: thumbnail == nil ? (single ? 46 : 54) : BasketGrid.thumbnailWidth,
                           height: single ? 48 : (folder == nil ? 54 : 42))
                if temporary, thumbnail != nil {
                    // A scratch UUID adds no visual distinction to thumbnails.
                    // Preserve the actual name for help, copying, drag and export.
                    HStack(spacing: 4) {
                        Image(systemName: "clock").font(.caption2).foregroundStyle(.secondary)
                        Text("\(item.url.pathExtension.uppercased()) 图片").font(.callout)
                    }
                    .lineLimit(1)
                } else {
                    Text(verbatim: item.url.lastPathComponent)
                        .font(single ? .body : .callout).lineLimit(single ? 2 : 1).truncationMode(.middle)
                }
                if let folder {
                    Text(verbatim: folder).font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .padding(.horizontal, single ? 22 : 5)
        .frame(maxWidth: .infinity, alignment: single ? .leading : .center)
        .frame(height: layout.height)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(hovering ? 0.08 : 0))
                .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
        }
        .overlay(alignment: .topLeading) {
            if selected || hovering {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(selected ? Color.white : Color.secondary, Color.accentColor)
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 23, height: 23)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            if temporary, thumbnail == nil {
                let beside = !single && preview != nil
                Image(systemName: "clock")
                    .font(.caption2).foregroundStyle(.secondary)
                    .frame(width: 23, height: 23)
                    .offset(x: (selected || hovering) && beside ? 15 : 0,
                            y: (selected || hovering) && !beside ? 17 : 0)
                    .allowsHitTesting(false)
            }
        }
        .overlay { BasketDragHandle(basket: basket, item: item) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(preview ?? item.url.lastPathComponent)
        .accessibilityValue(selected ? "已选" : "未选")
        .accessibilityHint(preview == nil ? item.url.path : "点选后可复制完整正文")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { basket.toggleSelection(item) }
        .accessibilityAction(named: "从中转站移除") { basket.remove(item) }
        .overlay(alignment: .topTrailing) {
            Button { basket.remove(item) } label: {
                Image(systemName: "minus.circle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .focused($removeFocused)
            .opacity(hovering || removeFocused ? 1 : 0)
            .allowsHitTesting(hovering || removeFocused)
            .accessibilityLabel("移除\(preview ?? item.url.lastPathComponent)")
            .help("从中转站移除，保留原文件")
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: selected)
        .onHover { hovering = $0 }
    }
}

struct BasketTitleHandle: NSViewRepresentable {
    final class Handle: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}
}

private struct BasketDragHandle: NSViewRepresentable {
    let basket: FileBasketController
    let item: FileBasket.Item

    func makeNSView(context: Context) -> BasketDragSource { BasketDragSource() }
    func updateNSView(_ view: BasketDragSource, context: Context) {
        view.basket = basket
        view.item = item
    }
}

/// One pasteboard writer per URL is essential. A single provider with many
/// representations exposes only the first file to Finder and upload targets.
final class BasketDragSource: NSView, NSDraggingSource {
    weak var basket: FileBasketController?
    var item: FileBasket.Item? {
        willSet { if let item, newValue != item { basket?.hoverPreview.dismiss(item) } }
    }
    private var press: (event: NSEvent, item: FileBasket.Item?)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    func hovering(over original: FileBasket.Item) -> Bool {
        guard item == original, let window, window.isVisible, window.attachedSheet == nil,
              !isHiddenOrHasHiddenAncestor, NSEvent.pressedMouseButtons == 0 else { return false }
        return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        if let item, hovering(over: item) { basket?.preview(item, from: self) }
    }
    override func mouseExited(with event: NSEvent) {
        if let item { basket?.hoverPreview.dismiss(item) }
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let item, newWindow !== window { basket?.hoverPreview.dismiss(item) }
        super.viewWillMove(toWindow: newWindow)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
    override func mouseDown(with event: NSEvent) { press = (event, item) }
    override func mouseUp(with event: NSEvent) {
        defer { press = nil }
        guard let press, let original = press.item, item == original,
              bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        basket?.toggleSelection(original)
    }

    private enum ItemAction { case copyText, copyPath, copyName, reveal, remove }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let item, let basket else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ symbol: String, _ action: ItemAction) {
            let command = menu.addItem(withTitle: title, action: #selector(performItemAction(_:)), keyEquivalent: "")
            command.target = self
            command.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            // A collection may finish while the menu is tracking. Keep the original reference.
            command.representedObject = (item, action)
            command.isEnabled = action == .remove || (!basket.collecting && !basket.readingText)
        }
        if basket.isExcerpt(item) { add("复制文本", "text.alignleft", .copyText) }
        add("复制路径", "link", .copyPath)
        add("复制文件名", "doc.on.doc", .copyName)
        menu.addItem(.separator())
        add("在访达中显示", "folder", .reveal)
        add("从中转站移除", "minus.circle", .remove)
        return menu
    }

    @objc private func performItemAction(_ sender: NSMenuItem) {
        guard let basket, let (original, action) = sender.representedObject as? (FileBasket.Item, ItemAction),
              basket.contents.items.contains(original) else { return }
        switch action {
        case .copyText: basket.copyExcerpts(original)
        case .copyPath: basket.copyPaths(original)
        case .copyName: basket.copyNames(original)
        case .reveal: basket.reveal(original)
        case .remove: basket.remove(original)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press, let original = press.item, original == item, let basket else { return }
        let start = press.event
        let point = convert(start.locationInWindow, from: nil)
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(point.x - current.x, point.y - current.y) > 3 else { return }
        self.press = nil
        let urls = basket.dragURLs(original)
        guard !urls.isEmpty else { return }
        let files = urls.map { url in
            let drag = NSDraggingItem(pasteboardWriter: url as NSURL)
            drag.setDraggingFrame(NSRect(x: point.x - 18, y: point.y - 18, width: 36, height: 36),
                                  contents: NSWorkspace.shared.icon(forFile: url.path))
            return drag
        }
        let session = beginDraggingSession(with: files, event: start, source: self)
        session.draggingFormation = .pile
    }

    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
