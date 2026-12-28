import MacMouseCore
import SwiftUI

struct ShortcutListView: View {
    @ObservedObject var library: ShortcutLibrary
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("快捷指令").font(.headline)
                Spacer()
                Button(action: library.dismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3).symbolRenderingMode(.hierarchical)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("关闭")
                .help("关闭 (Esc)")
            }
            .frame(height: 28)
            .padding(.horizontal, 6)
            search
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Button("打开「快捷指令」…", action: library.openApp)
                    .buttonStyle(.borderless)
                Spacer()
                if !library.loading && !library.items.isEmpty {
                    Text("↑↓ 选择    ↩ 运行")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 5)
        }
        .padding(14)
        .panelSurface()
        .onAppear { focused = true }
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索快捷指令", text: $library.query)
                .textFieldStyle(.plain)
                .focused($focused)
                .autocorrectionDisabled()
                .accessibilityIdentifier("MacMouse.ShortcutSearch")
            if !library.query.isEmpty {
                Button {
                    library.query = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .accessibilityLabel("清除搜索")
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .panelSearchField(focused: focused)
    }

    @ViewBuilder private var content: some View {
        if library.loading {
            ProgressView("正在读取快捷指令…").controlSize(.small)
        } else if library.failed {
            ContentUnavailableView {
                Label("无法读取快捷指令", systemImage: "exclamationmark.triangle")
            } actions: {
                Button("重试", action: library.refresh)
            }
        } else if library.items.isEmpty {
            ContentUnavailableView("还没有快捷指令", systemImage: "square.stack.3d.up",
                                   description: Text("在「快捷指令」中创建后，再打开此面板。"))
        } else {
            let rows = library.results
            if rows.isEmpty {
                ContentUnavailableView("未找到快捷指令", systemImage: "magnifyingglass")
            } else {
                let selection = library.selectedID ?? rows.first?.id
                ScrollViewReader { reader in
                    List(rows) { item in
                        ShortcutListRow(item: item, selected: selection == item.id) {
                            library.runItem(item)
                        }
                        .id(item.id)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                        .listRowSeparator(.hidden)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .onChange(of: selection) { _, id in
                        if let id { reader.scrollTo(id) }
                    }
                }
                .privacySensitive()
            }
        }
    }
}

private struct ShortcutListRow: View {
    let item: AppleShortcut
    let selected: Bool
    let run: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: run) {
            HStack(spacing: 10) {
                Image(systemName: "play.fill")
                    .font(.caption).foregroundStyle(.tint)
                Text(verbatim: item.name)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(hovering ? 0.07 : 0))
        }
        .onHover { hovering = $0 }
        .accessibilityLabel(Text(verbatim: item.name))
        .accessibilityHint("运行快捷指令")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
