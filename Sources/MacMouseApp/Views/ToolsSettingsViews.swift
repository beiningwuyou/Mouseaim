import AppKit
import MacMouseCore
import SwiftUI

private struct ToolSummary<Actions: View>: View {
    let pane: SettingsSection
    let title: String
    var hint: String? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 12) {
            SettingsGlyph(pane: pane, size: 38)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                if let hint {
                    Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            actions()
        }
        .padding(.vertical, 6)
    }
}

struct BasketSettingsView: View {
    @ObservedObject var appState: AppState

    private var enabled: Bool { appState.config.preferences.fileBasketEnabled }
    var body: some View {
        Form {
            Section {
                ToolSummary(pane: .basket, title: "中转站") {
                    if appState.config.preferences.enabled {
                        Button("打开中转站") { appState.performQuickTool("fileBasket") }.disabled(!enabled)
                    } else {
                        Button("恢复全部增强", action: appState.requestGlobalToggle)
                    }
                    Toggle("启用中转站", isOn: appState.preference(\.fileBasketEnabled)).labelsHidden()
                }
            }
            Section("拖动文件时打开中转站") {
                Picker("触发按键", selection: appState.preference(\.basketDragButton)) {
                    Text("不使用侧键").tag(BasketDragButton.off)
                    Text("后侧键").tag(BasketDragButton.back)
                    Text("前侧键").tag(BasketDragButton.front)
                }
                .disabled(!enabled)
                Toggle("左右摇晃文件时打开", isOn: appState.preference(\.shakeToShowBasket))
                    .disabled(!enabled)
            }
        }
        .formStyle(.grouped).toggleStyle(.switch)
    }
}

struct ClipboardSettingsView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var archive: CaptureArchive
    @State private var confirmClear = false
    private var history: Bool { appState.config.preferences.clipboardHistoryEnabled }

    var body: some View {
        Form {
            Section {
                ToolSummary(pane: .clipboard, title: "剪贴板历史",
                            hint: "保留最近 50 条，关闭、暂停全部增强或退出时清空。") {
                    if appState.config.preferences.enabled {
                        Button("清空历史…", role: .destructive) { confirmClear = true }.disabled(!history)
                        Button("查看历史…") { appState.performQuickTool("clipboard") }.disabled(!history)
                    } else {
                        Button("恢复全部增强", action: appState.requestGlobalToggle)
                    }
                    Toggle("启用剪贴板历史", isOn: appState.preference(\.clipboardHistoryEnabled)).labelsHidden()
                }
            }
            Section("文字存档") {
                Toggle(isOn: $archive.archiveText) {
                    Text("将最近 50 条文字保存为 TXT 明文")
                    Text("明文可能包含隐私信息，并随文件夹同步。")
                }
                .disabled(!history && !archive.archiveText)
                if !history {
                    Text("剪贴板历史已关闭，已暂停存档。").foregroundStyle(.secondary)
                }
            }
            ArchiveLocation(archive: archive, folder: .text)
        }
        .formStyle(.grouped).toggleStyle(.switch)
        .alert("清空剪贴板历史？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { appState.clipboardHistory.clear() }
        } message: {
            Text("仅清除内存中的历史。系统剪贴板和已存档的文件会保留。")
        }
    }
}

struct CaptureSettingsView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var archive: CaptureArchive

    var body: some View {
        Form {
            Section {
                ToolSummary(pane: .capture, title: "桌面贴图") {
                    Button("打开图片…", action: appState.screenshotPins.openImages)
                    Button("贴图总览") { appState.screenshotPins.showOverview() }
                }
                Picker(selection: $archive.behavior) {
                    ForEach(CaptureArchive.AfterCapture.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                } label: {
                    Text("截图后")
                    Text(archive.behavior == .review
                         ? "确认后才复制并存档。"
                         : "自动复制并存档。含敏感信息时可选「先编辑再复制」。")
                }
                Toggle("松开鼠标右键时直接截图", isOn: appState.preference(\.copyScreenshotImmediately))
                    .help("关闭后先确认选区。触控板框选始终需要确认。")
            }
            if !appState.screenCaptureAllowed {
                Section { ScreenPermissionRow(appState: appState) }
            }
            ArchiveLocation(archive: archive, folder: .pictures)
        }
        .formStyle(.grouped).toggleStyle(.switch)
    }
}

struct RecordingSettingsView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        Form {
            Section {
                ToolSummary(pane: .recording, title: appState.isRecording ? "本次录制" : "静音录屏") {
                    if appState.isRecording {
                        RecordingBar(controls: appState.recorder.controls)
                    } else if #available(macOS 15, *) {
                        Button("选择录屏区域…", systemImage: "viewfinder") { appState.performQuickTool("record") }
                            .disabled(!appState.config.preferences.enabled)
                    }
                }
                if #available(macOS 15, *) {
                    if !appState.config.preferences.enabled && !appState.isRecording {
                        LabeledContent("全部增强已暂停") {
                            Button("恢复全部增强", action: appState.requestGlobalToggle)
                        }
                    }
                } else {
                    Text("录屏需要 macOS 15 或更高版本。").foregroundStyle(.secondary)
                }
                if let url = appState.recorder.lastRecording {
                    LabeledContent {
                        Button("打开") { appState.recorder.open(url) }
                        Button("转为 GIF") { appState.recorder.exportGIF(url) }
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    } label: {
                        Text("上次录屏")
                        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
                    }
                }
                LabeledContent {
                    Button("选择录屏…") {
                        appState.recorder.chooseRecordingForGIF(in: appState.archive.directory(.movies))
                    }
                } label: {
                    Text("转为 GIF")
                }
            }
            if !appState.screenCaptureAllowed {
                Section { ScreenPermissionRow(appState: appState) }
            }
            ArchiveLocation(archive: appState.archive, folder: .movies)
        }
        .formStyle(.grouped)
    }
}

private struct ArchiveLocation: View {
    @ObservedObject var archive: CaptureArchive
    let folder: CaptureArchive.Folder
    private let archiveScope = "图片、视频和剪贴板共用存档位置。已有文件保留在原处。"

    var body: some View {
        Section {
            LabeledContent {
                Button("打开文件夹") { archive.open(folder) }
                Button("更改位置…", action: archive.chooseDirectory)
                    .help(archiveScope)
                    .accessibilityHint(archiveScope)
                if archive.root.standardizedFileURL != CaptureArchive.defaultRoot.standardizedFileURL {
                    Button("恢复默认") { archive.setRoot(CaptureArchive.defaultRoot) }
                        .help(archiveScope)
                        .accessibilityHint(archiveScope)
                }
            } label: {
                Label((archive.directory(folder).path as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(archive.directory(folder).path)
            }
            if let warning = archive.warning {
                Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
        } header: {
            Text("存档位置")
        }
    }
}
