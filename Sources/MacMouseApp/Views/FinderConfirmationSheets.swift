import AppKit
import MacMouseCore
import SwiftUI
import UniformTypeIdentifiers

public struct CustomActionConfirmContext: Equatable {
    public let action: CustomAction
    public let scene: FinderScene
    public let targetDirectory: URL?
    public let selectedFiles: [URL]
}

/// Secondary confirmation sheet for configured custom actions invoked from FinderSync.
/// Prevents untrusted external handoffs from auto-sending keystrokes or running commands without user approval.
struct CustomActionConfirmSheet: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var appState: AppState
    let context: CustomActionConfirmContext

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("执行「\(context.action.name)」？", systemImage: context.action.type.symbolName)
                .font(.title3.bold())

            Form {
                LabeledContent("访达菜单", value: context.scene.title)
                LabeledContent(context.action.type.rawValue) {
                    Text(context.action.target)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.columns)

            let paths = displayPaths
            GroupBox(targetSummaryTitle) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(paths.indices, id: \.self) { index in
                            Text(paths[index]).textSelection(.enabled)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: CGFloat(min(4, paths.count)) * 32 + 8)
            }
            if context.action.type == .shortcut {
                Text("确认后将切回访达，再发送此快捷键。")
                    .font(.callout).foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("确认执行") {
                    dismiss()
                    appState.executeConfirmedFinderCustomAction(context)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 460)
    }

    private var targetSummaryTitle: String {
        context.selectedFiles.isEmpty ? "所在文件夹" : "已选择 \(context.selectedFiles.count) 个项目"
    }

    private var displayPaths: [String] {
        if !context.selectedFiles.isEmpty {
            return context.selectedFiles.map(\.path)
        }
        if let dir = context.targetDirectory {
            return [dir.path]
        }
        return ["未指定路径"]
    }
}

/// Real "打开方式" application chooser sheet allowing users to pick an installed app to open selected files.
struct OpenWithAppSheet: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var appState: AppState
    let files: [URL]

    private var recommendedApps: [URL] {
        guard let first = files.first else { return [] }
        let urls = NSWorkspace.shared.urlsForApplications(toOpen: first)
        var seen: Set<String> = []
        return urls.filter { seen.insert($0.standardizedFileURL.path).inserted }
            .sorted { $0.deletingPathExtension().lastPathComponent.localizedCaseInsensitiveCompare($1.deletingPathExtension().lastPathComponent) == .orderedAscending }
    }

    @State private var selectedApp: URL?
    @State private var candidates: [URL] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("打开方式").font(.title3.bold())
                Text(files.count == 1
                     ? "选择应用以打开「\(files[0].lastPathComponent)」。"
                     : "选择应用以打开 \(files.count) 个项目。")
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            List(candidates, id: \.self, selection: $selectedApp) { url in
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable()
                        .frame(width: 26, height: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(FileManager.default.displayName(atPath: url.path))
                        Text(url.path).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .padding(.vertical, 3)
                .tag(url)
            }
            .contextMenu(forSelectionType: URL.self) { urls in
                if let url = urls.first {
                    Button("打开") { openWith(appURL: url) }
                }
            } primaryAction: { urls in
                if let url = urls.first { openWith(appURL: url) }
            }
            .overlay {
                if candidates.isEmpty {
                    ContentUnavailableView("无推荐应用", systemImage: "app.dashed",
                                           description: Text("点按「选择其他应用」来指定打开方式。"))
                }
            }
            .frame(height: 244)
            .onAppear {
                candidates = recommendedApps
                if let first = files.first,
                   let app = NSWorkspace.shared.urlForApplication(toOpen: first), candidates.contains(app) {
                    selectedApp = app
                }
            }
            HStack {
                Button("选择其他应用…", action: chooseOtherApplication)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("打开") {
                    if let selectedApp { openWith(appURL: selectedApp) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selectedApp == nil)
            }
        }
        .padding(22)
        .frame(width: 460)
    }

    private func openWith(appURL: URL) {
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open(files, withApplicationAt: appURL, configuration: config) { _, error in
            Task { @MainActor in
                if let error {
                    appState.showToast("打开失败：\(error.localizedDescription)")
                } else {
                    let name = FileManager.default.displayName(atPath: appURL.path)
                    appState.showToast("已使用「\(name)」打开 \(files.count) 个项目")
                }
            }
        }
        dismiss()
    }

    private func chooseOtherApplication() {
        let panel = NSOpenPanel()
        panel.title = "选择用于打开文件的应用"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let appURL = panel.url {
            openWith(appURL: appURL)
        }
    }
}

/// Confirmation sheet before reading and copying a file's text contents triggered via external handoff.
struct CopyContentConfirmSheet: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var appState: AppState
    let fileURL: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("复制文件内容？").font(.title3.bold())
            Text("将读取此 UTF-8 文本文件，并替换剪贴板上的内容。")
                .font(.callout).foregroundStyle(.secondary)
            GroupBox {
                Text(fileURL.path)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("复制") {
                    do {
                        let text = try FinderFileOperations.readTextContent(of: fileURL)
                        appState.copyToClipboard(text)
                        appState.showToast("已复制「\(fileURL.lastPathComponent)」的文本内容")
                    } catch {
                        appState.showToast(error.localizedDescription)
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 430)
    }
}
