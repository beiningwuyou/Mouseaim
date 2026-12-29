import SwiftUI

/// Keep the category strip stationary when switching to a shorter or longer list.
struct PhrasePaletteLayout {
    let count: Int
    let showsCategories: Bool
    static let gripHeight: CGFloat = 18
    static let categoryHeight: CGFloat = 36
    static let rowHeight: CGFloat = 30
    static let bottomInset: CGFloat = 8

    var size: CGSize {
        let header = Self.gripHeight + (showsCategories ? Self.categoryHeight : 0)
        let content = count == 0 ? 80 : CGFloat(min(count, 14)) * Self.rowHeight
        return CGSize(width: 400, height: header + content + Self.bottomInset)
    }

    func frame(topLeft: NSPoint, in visible: NSRect) -> NSRect {
        PalettePlacement.frame(anchor: topLeft, height: size.height, in: visible, panelWidth: size.width)
    }
}

struct PhraseListView: View {
    @ObservedObject var library: PhraseLibrary
    @State private var hovered: UUID?

    var body: some View {
        let rows = library.visibleItems
        VStack(spacing: 0) {
            Capsule().fill(.primary.opacity(0.19))
                .frame(width: 28, height: 3)
                .frame(maxWidth: .infinity, minHeight: PhrasePaletteLayout.gripHeight)
                .overlay { PhraseWindowHandle().accessibilityLabel("拖动窗口") }
            if library.showsPaletteCategories {
                PhraseCategories(library: library, selection: $library.selectedCategory)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)
                    .frame(height: PhrasePaletteLayout.categoryHeight)
                    .background { PhraseWindowHandle() }
                    .overlay(alignment: .bottom) { Divider().padding(.horizontal, 14) }
            }
            if rows.isEmpty {
                Text(library.error ?? "请在「设置 → 常用语」中添加常用语。")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .padding(.horizontal, 20).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                list(rows)
            }
        }
        .padding(.bottom, PhrasePaletteLayout.bottomInset)
        .panelSurface(radius: 16)
    }

    private func list(_ rows: [Phrase]) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { phrase in
                        let highlighted = library.selectedID == phrase.id
                        Button {
                            library.copy(phrase, paste: true)
                        } label: {
                            Text(verbatim: phrase.title)
                                .font(.body).lineLimit(1).truncationMode(.middle)
                                .padding(.horizontal, 12)
                                .frame(maxWidth: .infinity, minHeight: PhrasePaletteLayout.rowHeight, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(highlighted ? Color.accentColor.opacity(0.16) : .clear,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityAddTraits(highlighted ? .isSelected : [])
                        .accessibilityHint("粘贴到原应用")
                        .help(Text(verbatim: phrase.preview))
                        .onHover { inside in
                            if inside {
                                hovered = phrase.id
                                library.highlight(phrase)
                            } else if hovered == phrase.id {
                                hovered = nil
                            }
                        }
                        .id(phrase.id)
                    }
                }.padding(.horizontal, 8)
            }
            .onChange(of: library.selectedCategory) {
                hovered = nil
                if let first = rows.first { reader.scrollTo(first.id, anchor: .top) }
            }
            .onChange(of: library.selectedID) { _, id in
                if let id, hovered != id { reader.scrollTo(id) }
            }
        }.privacySensitive()
    }
}

/// Track the original grab point in screen space. A nonactivating panel keeps
/// focus during the move without entering AppKit's window-drag tracking loop.
private struct PhraseWindowHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {}

    final class Handle: NSView {
        private var offset: NSPoint?
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) { offset = event.locationInWindow }
        override func mouseUp(with event: NSEvent) { offset = nil }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let offset else { return }
            let point = event.cgEvent?.unflippedLocation ?? window.convertPoint(toScreen: event.locationInWindow)
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? window.screen else { return }
            let topLeft = NSPoint(x: point.x - offset.x, y: point.y - offset.y + window.frame.height)
            let next = PalettePlacement.frame(anchor: topLeft, height: window.frame.height,
                                              in: screen.visibleFrame, panelWidth: window.frame.width)
            window.setFrameOrigin(next.origin)
        }
    }
}
