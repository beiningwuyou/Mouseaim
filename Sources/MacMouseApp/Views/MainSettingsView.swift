import AppKit
import MacMouseCore
import SwiftUI

struct MainSettingsView: View {
    @ObservedObject var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var restoreSidebar = false
    @State private var showingHelp = false

    private var pauseLabel: String {
        if !appState.config.preferences.enabled { return "恢复全部增强" }
        return appState.mousePaused ? "恢复鼠标与触控板" : "暂停鼠标与触控板"
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SettingsSidebar(appState: appState)
        } detail: {
            VStack(spacing: 0) {
                if appState.saveFailed {
                    HStack {
                        Label("更改未保存，请检查磁盘空间和写入权限。", systemImage: "exclamationmark.triangle")
                        Spacer()
                        Button("重试") { appState.persistConfig(toast: "设置已保存") }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 9)
                    .background(.orange.opacity(0.1))
                }
                detail
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .navigationTitle(appState.selectedSection.title)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if appState.selectedSection == .general {
                        Button("刷新状态", systemImage: "arrow.clockwise", action: appState.refreshWithFeedback)
                            .help("重新检查辅助功能、鼠标和访达扩展")
                    } else if !appState.isAccessibilityTrusted {
                        Button("检查权限", systemImage: "lock.trianglebadge.exclamationmark") {
                            appState.selectSection(.general)
                            appState.refreshPermissionsAndDevices()
                        }
                        .help("检查辅助功能权限")
                    }
                    Button(action: appState.toggleMousePause) {
                        Label(pauseLabel, systemImage: appState.config.preferences.enabled && !appState.mousePaused ? "pause" : "play")
                            .labelStyle(.iconOnly)
                            .accessibilityLabel(pauseLabel)
                    }
                    .help(appState.config.preferences.enabled ? "\(pauseLabel)，保留剪贴板历史、录制和访达菜单" : pauseLabel)
                    Button("查看本页帮助", systemImage: "questionmark.circle") { showingHelp.toggle() }
                        .labelStyle(.iconOnly)
                        .help("查看「\(appState.selectedSection.title)」帮助")
                        .popover(isPresented: $showingHelp, arrowEdge: .top) {
                            SettingsHelp(section: appState.selectedSection, button: appState.selectedButton,
                                         config: appState.config)
                        }
                }
            }
            .overlay(alignment: .bottom) {
                if let toast = appState.toastMessage {
                    HStack(spacing: 12) {
                        Text(toast).font(.callout.weight(.medium)).multilineTextAlignment(.center)
                        if appState.canUndoBinding {
                            Button("撤销", action: appState.undoBindingChange)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .controlSurface(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .frame(maxWidth: 530).padding(.bottom, 20)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                    .allowsHitTesting(appState.canUndoBinding)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        // Only react on threshold crossings. The native sidebar button must
        // still work at any width, including a user's explicit choice to hide it.
        .onGeometryChange(for: Bool.self) { geometry in
            SettingsWindowLayout.fitsSidebar(width: geometry.size.width)
        } action: { fits in
            if !fits {
                restoreSidebar = columns != .detailOnly
                columns = .detailOnly
            } else if restoreSidebar {
                restoreSidebar = false
                columns = .all
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: appState.toastMessage)
        .alert("暂停全部增强？", isPresented: $appState.confirmingPause) {
            Button("取消", role: .cancel) {}
            Button("暂停全部增强", role: .destructive) {
                if appState.config.preferences.enabled { appState.toggleEnabled() }
            }
        } message: {
            Text(appState.isRecording
                 ? "将停止录屏并保存视频，清空剪贴板历史，隐藏中转站，暂停鼠标、触控板和访达自定义菜单。已存档文件会保留。"
                 : "将暂停鼠标、触控板和访达自定义菜单，隐藏中转站并清空剪贴板历史。系统剪贴板和已存档文件会保留。")
        }
        .sheet(isPresented: $appState.showingGuide, onDismiss: appState.guideDismissed) {
            GuideView(appState: appState)
        }
        .sheet(item: $appState.finderSheet) { sheet in
            switch sheet.content {
            case let .newFile(directory, template):
                NewFileSheet(appState: appState, directory: directory, template: template)
            case let .createFolder(directory):
                CreateFolderSheet(appState: appState, directory: directory)
            case let .batchRename(realURLs):
                BatchRenameSheet(appState: appState, realURLs: realURLs)
            case let .customAction(context):
                CustomActionConfirmSheet(appState: appState, context: context)
            case let .openWith(files):
                OpenWithAppSheet(appState: appState, files: files)
            case let .copyContent(fileURL):
                CopyContentConfirmSheet(appState: appState, fileURL: fileURL)
            }
        }
        .sheet(item: $appState.presentedLiveRadialContext) { ctx in
            LiveRadialPanelSheet(appState: appState, context: ctx)
        }
    }

    @ViewBuilder private var detail: some View {
        switch appState.selectedSection {
        case .privacy: PrivacySettingsView(appState: appState)
        case .general: GeneralSettingsView(appState: appState)
        case .scroll: ScrollSettingsView(appState: appState)
        case .keys: KeysGesturesView(appState: appState)
        case .menu: FinderMenuView(appState: appState)
        case .basket: BasketSettingsView(appState: appState)
        case .phrases: PhraseSettingsView(library: appState.phrases, ai: appState.ai)
        case .clipboard: ClipboardSettingsView(appState: appState, archive: appState.archive)
        case .capture: CaptureSettingsView(appState: appState, archive: appState.archive)
        case .recording: RecordingSettingsView(appState: appState)
        case .panel: RadialPanelView(appState: appState)
        case .library: ActionLibraryView(appState: appState)
        case .rules: AppRulesView(appState: appState)
        case .aiServices: AIServicesView(ai: appState.ai)
        case .skills: AISkillsView(appState: appState, ai: appState.ai)
        }
    }
}
