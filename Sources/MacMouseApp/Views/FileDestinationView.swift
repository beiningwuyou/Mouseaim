import AppKit
import MacMouseCore
import SwiftUI

struct FileDestinationView: View {
    @ObservedObject var model: FileDestinationController
    @FocusState private var searching: Bool

    private var title: String {
        if model.undoing { return "撤销上次移动" }
        if model.mode == .open { return model.mode.title }
        let action = model.mode == .copy ? "复制" : "移动"
        return "\(action) \(model.sources.count) 个项目"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.report == nil {
                HStack {
                    Text(title).font(.title3.bold())
                    if model.busy { ProgressView().controlSize(.small) }
                    Spacer()
                    if model.preview == nil {
                        Button("收藏文件夹…", systemImage: "star") { model.browse(addFavorite: true) }
                        Button("其他位置…") { model.browse(addFavorite: false) }
                    }
                }
            }

            if let report = model.report {
                summary(report)
            } else if let preview = model.preview {
                confirmation(preview)
            } else {
                chooser
            }
        }
        .padding(20)
        .frame(width: 610, height: 460)
        .disabled(model.busy)
    }

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索文件夹名称或路径", text: $model.query)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .autocorrectionDisabled()
                if !model.query.isEmpty {
                    Button("清除搜索", systemImage: "xmark.circle.fill") {
                        model.query = ""
                        searching = true
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .labelStyle(.iconOnly)
                }
            }
            .panelSearchField(focused: searching)

            let sections = folders
            List {
                ForEach(sections, id: \.name) { group in
                    Section(group.name) {
                        ForEach(group.items, id: \.path) { directory in
                            row(directory)
                        }
                    }
                }
            }
            .listStyle(.inset)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                if sections.isEmpty {
                    ContentUnavailableView("没有匹配的目录", systemImage: "magnifyingglass",
                        description: Text("试试其他关键词，或从「其他位置」选择文件夹。"))
                }
            }

            if let error = model.error {
                Text(error).foregroundStyle(.red).lineLimit(2).help(error)
            }
            HStack {
                if model.lastMove != nil && model.mode == .open {
                    undoButton
                } else if model.mode == .open {
                    Text("可将目录图标拖入打开或存储对话框。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !model.recent.isEmpty {
                    Button("清除最近目录", action: model.clearRecent).buttonStyle(.borderless)
                }
                Spacer()
                Button("取消", action: model.dismiss).keyboardShortcut(.cancelAction)
            }
        }
        .onAppear { searching = true }
    }

    private struct FolderGroup {
        let name: String
        let items: [URL]
    }

    private var folders: [FolderGroup] {
        let query = model.query.trimmingCharacters(in: .whitespacesAndNewlines)
        var paths = Set<String>()
        let groups = [
            FolderGroup(name: "收藏", items: model.favorites),
            FolderGroup(name: "常用位置", items: Self.standardFolders.map(\.url)),
            FolderGroup(name: "最近使用", items: model.recent),
            FolderGroup(name: "访达窗口", items: model.finderWindows)
        ]
        return groups.compactMap { group in
            let urls = group.items.filter { url in
                paths.insert(url.path).inserted && (query.isEmpty ||
                    label(url).name.localizedStandardContains(query) || url.path.localizedStandardContains(query))
            }
            return urls.isEmpty ? nil : FolderGroup(name: group.name, items: urls)
        }
    }

    private static let standardFolders: [(url: URL, name: String, symbol: String)] = {
        let manager = FileManager.default
        let common: [(FileManager.SearchPathDirectory, String, String)] = [
            (.desktopDirectory, "桌面", "desktopcomputer"),
            (.downloadsDirectory, "下载", "arrow.down.circle"),
            (.documentDirectory, "文稿", "doc")
        ]
        return common.compactMap { path, name, icon in
            manager.urls(for: path, in: .userDomainMask).first.map { ($0, name, icon) }
        } + [(manager.homeDirectoryForCurrentUser, "个人主目录", "house")]
    }()

    private func label(_ url: URL) -> (name: String, symbol: String) {
        if let match = Self.standardFolders.first(where: { $0.url.path == url.path }) {
            return (match.name, match.symbol)
        }
        return (url.lastPathComponent, "folder")
    }

    private func row(_ directory: URL) -> some View {
        let favorite = model.isFavorite(directory)
        let item = label(directory)
        return HStack(spacing: 10) {
            Image(systemName: item.symbol)
                .font(.title3).foregroundStyle(.tint)
                .frame(width: 24, height: 34)
                .contentShape(Rectangle())
                .onDrag { NSItemProvider(object: directory as NSURL) }
                .help("拖入系统打开或存储对话框")
            Button {
                model.choose(directory)
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).fontWeight(.medium)
                        Text(displayPath(directory)).font(.caption).foregroundStyle(.secondary)
                    }
                    .lineLimit(1).truncationMode(.middle)
                    Spacer()
                }
                .frame(height: 34)
                .contentShape(Rectangle())
            }
            .help(directory.path)
            Button(favorite ? "取消收藏" : "收藏", systemImage: favorite ? "star.fill" : "star") {
                model.toggleFavorite(directory)
            }
            .labelStyle(.iconOnly)
            .foregroundStyle(favorite ? Color.orange : Color.secondary)
            .help(favorite ? "取消收藏" : "收藏")
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("复制目录路径", systemImage: "link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(directory.path, forType: .string)
            }
            Button(favorite ? "取消收藏" : "收藏", systemImage: favorite ? "star.slash" : "star") {
                model.toggleFavorite(directory)
            }
        }
    }

    @ViewBuilder private func confirmation(_ plan: FileTransfer.Plan) -> some View {
        if !model.undoing, let directory = plan.entries.first?.destination.deletingLastPathComponent() {
            Label(displayPath(directory), systemImage: "folder")
                .lineLimit(1).truncationMode(.middle).help(directory.path)
        }
        Table(plan.entries) {
            TableColumn("原项目") { entry in
                pathLabel(entry.source)
            }
            TableColumn(model.undoing ? "恢复到" : "目标名称") { entry in
                pathLabel(entry.destination, highlight: entry.isRenamed && !model.undoing)
            }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        let count = plan.entries.filter(\.isRenamed).count
        if model.undoing {
            Text("将移回原目录。原位置被占用或项目已被替换时会跳过。")
                .font(.callout).foregroundStyle(.secondary)
        } else if count > 0 {
            Text("\(count) 项重名，已自动编号，保留原有项目。")
                .font(.callout).foregroundStyle(.secondary)
        }

        HStack {
            if !model.undoing {
                Button("重新选择", action: model.resetPreview)
            }
            Spacer()
            Button("取消", action: model.dismiss).keyboardShortcut(.cancelAction)
            Button(model.undoing ? "确认撤销" : plan.operation == .copy ? "确认复制" : "确认移动", action: model.confirm)
                .keyboardShortcut(.defaultAction)
        }
    }

    private func displayPath(_ directory: URL) -> String {
        (directory.path as NSString).abbreviatingWithTildeInPath
    }

    private func pathLabel(_ url: URL, highlight: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(url.lastPathComponent)
                .foregroundStyle(highlight ? Color.accentColor : Color.primary)
            Text(displayPath(url.deletingLastPathComponent()))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .lineLimit(1).truncationMode(.middle)
        .help(url.path)
    }

    @ViewBuilder private func summary(_ report: FileTransfer.Report) -> some View {
        let action = model.undoing ? "撤销" : model.mode == .copy ? "复制" : "移动"
        let message = "已\(action) \(report.completed.count) 项"
        if report.failures.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 40))
                    .foregroundStyle(.green).accessibilityHidden(true)
                Text(message).font(.title2.bold())
                if !model.undoing, let entry = report.completed.first {
                    Text(entry.destination.deletingLastPathComponent().path)
                        .foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Label("\(message)，\(report.failures.count) 项失败", systemImage: "exclamationmark.triangle")
            List(report.failures) { failure in
                VStack(alignment: .leading, spacing: 4) {
                    Text(failure.entry.source.path).lineLimit(1).truncationMode(.middle)
                        .help(failure.entry.source.path)
                    Text(failure.message).font(.callout).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
        HStack {
            if model.lastMove != nil && (model.undoing || report.undo != nil) {
                undoButton
            }
            Spacer()
            if !report.completed.isEmpty {
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting(report.completed.map(\.destination))
                    model.dismiss()
                }
            }
            Button("完成", action: model.dismiss).keyboardShortcut(.defaultAction)
        }
        .onExitCommand(perform: model.dismiss)
    }

    private var undoButton: some View {
        Button("撤销上次移动…", systemImage: "arrow.uturn.backward", action: model.previewUndo)
    }
}
