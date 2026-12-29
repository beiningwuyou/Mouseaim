import SwiftUI

struct PhraseCategories: View {
    @ObservedObject var library: PhraseLibrary
    @Binding var selection: String?

    var body: some View {
        let categories = library.categories
        if !categories.isEmpty {
            let values = [nil] + categories.map(Optional.some) +
                (library.items.contains { $0.category.isEmpty } ? [""] : [])
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 3) {
                    ForEach(values, id: \.self) { value in
                        let current = value == selection
                        Button { selection = value } label: {
                            Text(verbatim: name(value))
                                .font(.callout.weight(current ? .semibold : .regular))
                                .foregroundStyle(current ? Color.white : Color.primary)
                                .padding(.horizontal, 9).frame(height: 25)
                                .background(current ? Color.accentColor : .clear, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(current ? .isSelected : [])
                    }
                }.fixedSize()
                Picker("分类", selection: $selection) {
                    ForEach(values, id: \.self) { value in Text(verbatim: name(value)).tag(value) }
                }.pickerStyle(.menu).frame(maxWidth: 248)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func name(_ value: String?) -> String {
        guard let value else { return "全部" }
        return value.isEmpty ? "未分类" : value
    }
}

struct PhraseSettingsRows<Actions: View>: View {
    @ObservedObject var library: PhraseLibrary
    let rows: [Phrase]
    let category: String?
    let query: String
    let onSelect: (Phrase) -> Void
    @ViewBuilder let actions: (Phrase) -> Actions

    @State private var generation = UUID()
    @State private var dragging: UUID?
    @State private var target: UUID?
    @State private var hovered: UUID?
    private let height: CGFloat = 60

    var body: some View {
        let categories = library.categories
        ScrollViewReader { reader in
            ScrollView {
                // Keep the source handle alive while the viewport scrolls past it.
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, phrase in
                        row(phrase, index: index, categories: categories).id(phrase.id)
                    }
                }
            }
            .onChange(of: category) { invalidateGrip() }
            .onChange(of: query) { invalidateGrip() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                if dragging != nil { invalidateGrip() }
            }
            .onChange(of: rows) { _, new in
                invalidateGrip()
                if let id = library.selectedID, new.contains(where: { $0.id == id }) { reader.scrollTo(id) }
                else if let first = new.first { reader.scrollTo(first.id, anchor: .top) }
            }
            .onDisappear { cancelDrag() }
        }
        .privacySensitive()
    }

    private func row(_ phrase: Phrase, index: Int, categories: [String]) -> some View {
        let pinned = phrase.isPinned
        let above = index > 0 && rows[index - 1].isPinned == pinned
        let below = index + 1 < rows.count && rows[index + 1].isPinned == pinned
        let isTarget = target == phrase.id
        let after = isTarget && (rows.firstIndex { $0.id == dragging } ?? index) < index
        return HStack(spacing: 9) {
            grip(phrase, index: index, enabled: (above || below) && !library.readOnly)
            Button { onSelect(phrase) } label: {
                summary(phrase).frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("编辑「\(phrase.title)」")
            .disabled(library.readOnly)
            Button { library.togglePin(phrase) } label: {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .foregroundStyle(pinned ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(PaletteButtonStyle())
            .accessibilityLabel((pinned ? "取消置顶" : "置顶") + "「\(phrase.title)」")
            .help(pinned ? "取消置顶" : "置顶").disabled(library.readOnly)
            actions(phrase)
        }
        .padding(.leading, 3).padding(.trailing, 9)
        .frame(height: height)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(hovered == phrase.id ? 0.055 : 0))
                .padding(.vertical, 1)
        }
        .opacity(dragging == phrase.id ? 0.48 : 1)
        .overlay(alignment: .top) {
            if index > 0 { Divider().padding(.leading, 29) }
        }
        .overlay(alignment: after ? .bottom : .top) {
            if isTarget { Capsule().fill(Color.accentColor).frame(height: 2) }
        }
        .onHover { inside in
            if inside { hovered = phrase.id } else if hovered == phrase.id { hovered = nil }
        }
        .contextMenu {
            Button(pinned ? "取消置顶" : "置顶", systemImage: pinned ? "pin.slash" : "pin") {
                library.togglePin(phrase)
            }.disabled(library.readOnly)
            Button("上移", systemImage: "arrow.up") { move(phrase, index: index, by: -1) }
                .disabled(!above || library.readOnly)
            Button("下移", systemImage: "arrow.down") { move(phrase, index: index, by: 1) }
                .disabled(!below || library.readOnly)
            if !categories.isEmpty {
                Menu("移至分类", systemImage: "folder") {
                    ForEach(categories + [""], id: \.self) { name in
                        Button(name.isEmpty ? "未分类" : name) {
                            var draft = phrase
                            draft.category = name
                            library.save(draft)
                        }.disabled(name == phrase.category)
                    }
                }.disabled(library.readOnly)
            }
        }
    }

    private func summary(_ phrase: Phrase) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(verbatim: phrase.title).fontWeight(.medium).layoutPriority(1)
                if category == nil && !phrase.category.isEmpty {
                    Text(verbatim: phrase.category).font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 4))
                }
            }
            Text(verbatim: phrase.preview).font(.callout).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func grip(_ phrase: Phrase, index: Int, enabled: Bool) -> some View {
        Canvas { context, size in
            for x in [-2.4, 2.4] {
                for y in [-4.8, 0, 4.8] {
                    let rect = CGRect(x: size.width/2 + x - 1.15, y: size.height/2 + y - 1.15,
                                      width: 2.3, height: 2.3)
                    context.fill(Path(ellipseIn: rect), with: .foreground)
                }
            }
        }
        .foregroundStyle(.secondary.opacity(enabled ? 0.7 : 0.2))
        .frame(width: 20, height: height - 6)
        .overlay {
            if enabled {
                PhraseGrip(id: phrase.id, height: height, generation: generation) { offset in
                    dragging = phrase.id
                    target = destination(index, offset: offset)?.id
                } onEnd: { offset in
                    defer { cancelDrag() }
                    if dragging == phrase.id, let offset { move(phrase, index: index, by: offset) }
                }
            }
        }
        .help(enabled ? "拖动排序，置顶与普通条目分别排序" : "同组中至少有两条时可拖动排序")
        .accessibilityLabel("拖动「\(phrase.title)」排序")
    }

    private func destination(_ index: Int, offset: Int?) -> Phrase? {
        guard let offset, offset != 0 else { return nil }
        let end = min(max(0, index + offset), rows.count - 1)
        guard end != index, rows[end].isPinned == rows[index].isPinned else { return nil }
        return rows[end]
    }

    private func move(_ phrase: Phrase, index: Int, by offset: Int) {
        guard let to = destination(index, offset: offset) else { return }
        library.move(phrase, to: to, after: offset > 0, category: category, query: query)
    }

    private func invalidateGrip() {
        generation = UUID()
        cancelDrag()
    }

    private func cancelDrag() {
        dragging = nil
        target = nil
    }
}
