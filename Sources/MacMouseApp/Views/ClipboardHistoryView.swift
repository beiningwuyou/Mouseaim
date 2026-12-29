import AppKit
import ImageIO
import MacMouseCore
import SwiftUI

struct ClipboardHistoryView: View {
    @ObservedObject var history: ClipboardHistory
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            header
            if history.enabled {
                search.disabled(history.confirmingClear)
                if history.needsPermission {
                    Text("已暂停记录。请在系统设置中始终允许 Mouseaim 读取剪贴板。")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                }
                entries.disabled(history.searching || history.confirmingClear)
            } else {
                ContentUnavailableView {
                    Label("剪贴板历史未开启", systemImage: "doc.on.clipboard")
                } description: {
                    Text("在内存中保留最近 50 条记录，退出时清空。\n如已开启文字存档，复制的文字也会保存为 TXT 文件。")
                } actions: {
                    if let enable = history.onEnableRequested {
                        Button("开启剪贴板历史", action: enable).buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .panelSurface()
        .onAppear { focused = history.enabled }
        .onChange(of: history.enabled) { _, enabled in focused = enabled }
    }

    private var header: some View {
        HStack(spacing: 12) {
            if history.confirmingClear {
                VStack(alignment: .leading, spacing: 3) {
                    Text("清空全部历史记录？").font(.headline)
                    Text("系统剪贴板和已有存档会保留。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("取消") { history.confirmingClear = false }
                Button("清空", role: .destructive) { history.clear() }
            } else {
                Text("剪贴板历史").font(.headline)
                Text("\(history.buffer.entries.count) 条").font(.callout).monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                if history.enabled, let privacy = history.privacy {
                    ClipboardPauseMenu(privacy: privacy)
                }
                if !history.buffer.entries.isEmpty {
                    Button("清空…") { history.confirmingClear = true }
                        .buttonStyle(.borderless)
                        .help("清空列表，保留已存档的文件")
                }
            }
            Button(action: history.dismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.title3).symbolRenderingMode(.hierarchical)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("关闭")
            .help("关闭")
        }
        .frame(minHeight: 28)
        .padding(.leading, 6)
    }

    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索文本、图片或文件", text: $history.query)
                .textFieldStyle(.plain)
                .focused($focused)
                .autocorrectionDisabled()
            if !history.query.isEmpty {
                Button {
                    history.query = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .accessibilityLabel("清除搜索")
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
            }
        }
        .panelSearchField(focused: focused)
    }

    @ViewBuilder private var entries: some View {
        let entries = history.results
        if entries.isEmpty {
            if history.query.isEmpty {
                ContentUnavailableView("暂无记录", systemImage: "doc.on.clipboard",
                    description: Text("接下来复制的文本、图片和文件会出现在这里。"))
            } else {
                ContentUnavailableView("未找到记录", systemImage: "magnifyingglass")
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(entries) { entry in
                        ClipboardHistoryRow(entry: entry,
                                            copy: { history.copy(entry) },
                                            paste: { history.copy(entry, paste: true) },
                                            pin: history.onPin == nil ? nil : { history.pin(entry) },
                                            add: history.onAddToBasket == nil ? nil : { history.addToBasket(entry) },
                                            remove: { history.remove(entry) })
                    }
                }
            }
            .privacySensitive()
            Text("点按记录可复制。点「粘贴」可插入原输入框。")
                .font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
        }
    }
}

struct ClipboardPauseMenu: View {
    @ObservedObject var privacy: PrivacyControls

    var body: some View {
        if let until = privacy.pausedUntil {
            Button("已暂停 · 恢复", action: privacy.resume)
                .buttonStyle(.borderless)
                .help("记录已暂停，将于 \(until.formatted(date: .omitted, time: .shortened)) 自动恢复")
        } else {
            Menu("暂停记录") {
                ForEach([5, 15, 60], id: \.self) { minutes in
                    Button("\(minutes) 分钟") { privacy.pause(minutes: minutes) }
                }
            }.menuStyle(.borderlessButton).fixedSize()
        }
    }
}

private struct ClipboardHistoryRow: View {
    let entry: ClipboardHistory.Entry
    let copy: () -> Void
    let paste: () -> Void
    let pin: (() -> Void)?
    let add: (() -> Void)?
    let remove: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var thumbnail: NSImage?

    var body: some View {
        HStack(spacing: 2) {
            Button(action: copy) {
                HStack(spacing: 10) {
                    icon.frame(width: 32, height: 32)
                    Text(verbatim: title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(entry.date, style: .time)
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .frame(height: 42)
                .contentShape(Rectangle())
            }
            .accessibilityHint("复制到剪贴板并关闭")
            Button(action: paste) {
                Text("粘贴")
                    .font(.callout)
                    .frame(minWidth: 36, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.tint)
            .accessibilityHint("粘贴到打开面板时的输入框")
            .help("粘贴到原输入框")
            if case .image = entry.content, let pin {
                Button(action: pin) {
                    Image(systemName: "pin")
                        .frame(width: 28, height: 32)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("贴到桌面")
                .help("贴到桌面，可裁剪、打码或分享")
            }
            if let add {
                Button(action: add) {
                    Image(systemName: "basket")
                        .frame(width: 28, height: 32)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("添加至中转站")
                .help("添加至中转站。文字可直接复制正文，图片可作为文件使用。")
            }
            Button(action: remove) {
                Image(systemName: "minus.circle")
                    .frame(width: 28, height: 32)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(.secondary)
            .accessibilityLabel("删除这条记录")
            .help("删除记录")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.07 : 0))
        }
        .onHover { hovering = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: hovering)
    }

    private var title: String {
        switch entry.content {
        case .text(let text):
            return text.drop(while: \.isWhitespace).prefix(180).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        case .files(let files):
            let name = files.first?.lastPathComponent ?? "文件"
            return files.count > 1 ? "\(name) 等 \(files.count) 项" : name
        case .image(_, _, let width, let height):
            return "图片  \(width) × \(height)"
        }
    }

    @ViewBuilder private var icon: some View {
        switch entry.content {
        case .text:
            Image(systemName: "text.alignleft").foregroundStyle(.secondary)
        case .files(let urls):
            let movie = ["mp4", "mov", "m4v"].contains(urls.first?.pathExtension.lowercased() ?? "")
            Image(systemName: urls.count > 1 ? "doc.on.doc" :
                (urls.first?.hasDirectoryPath == true ? "folder" : (movie ? "film" : "doc")))
                .foregroundStyle(.tint)
        case .image(let data, _, _, _):
            if let thumbnail {
                Image(nsImage: thumbnail).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
                    .task {
                        if let result = await ClipboardThumbnails.shared.thumbnail(data), !Task.isCancelled {
                            thumbnail = NSImage(cgImage: result, size: .zero)
                        }
                    }
            }
        }
    }

}

// Decode one preview at a time and only while its row is on screen.
actor ClipboardThumbnails {
    static let shared = ClipboardThumbnails()

    func thumbnail(_ data: Data, maxPixelSize: Int = 80) -> CGImage? {
        guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
