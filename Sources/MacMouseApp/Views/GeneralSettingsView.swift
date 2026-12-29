import AppKit
import MacMouseCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

struct GeneralSettingsView: View {
    @ObservedObject var appState: AppState
    @State private var showingResetConfirm = false
    @State private var showDetails = false
    @State private var diagnostics = false

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { appState.config.preferences.enabled },
                    set: { if $0 != appState.config.preferences.enabled { appState.requestGlobalToggle() } }
                )) {
                    Text("启用 Mouseaim 增强")
                }
                loginItemRow
                LabeledContent("快速开始") {
                    Button("使用引导…") { appState.showingGuide = true }
                    Button("设备诊断…") { diagnostics = true }
                }
            }
            Section("系统权限") {
                accessibilityRow
                if !appState.isAccessibilityTrusted {
                    applicationLocationRow
                }
                ScreenPermissionRow(appState: appState)
                if appState.eventTapStatus == .tapUnavailable {
                    LabeledContent {
                        if !CGPreflightListenEventAccess() {
                            Button("检查输入监控", action: appState.openInputMonitoringSettings)
                        }
                        Button("重试", action: appState.refreshWithFeedback)
                    } label: {
                        Text("鼠标监听未启动")
                        Text("请重试，或退出并重新打开 Mouseaim。")
                    }
                }
                LabeledContent {
                    if appState.finderNeedsReconnect {
                        Button("重新连接", action: appState.reconnectFinderSync)
                            .disabled(appState.reconnectingFinderSync)
                    }
                    Button("打开扩展设置", action: appState.openExtensionSystemSettings)
                } label: {
                    Label("访达扩展 · \(appState.finderExtensionSummary)", systemImage: "puzzlepiece.extension")
                }
                DisclosureGroup("查看运行详情", isExpanded: $showDetails) {
                    if appState.isAccessibilityTrusted {
                        applicationLocationRow
                    } else if appState.mouseAccess == .missing {
                        Text("已授权仍无效？请核对路径，移除旧授权后重新添加当前应用。")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    LabeledContent("辅助功能", value: appState.mouseAccess.label)
                    LabeledContent("鼠标监听", value: appState.eventTapController.tapIsLive ? "运行中" : "未运行")
                    LabeledContent("右键手势", value: appState.eventTapController.secondaryClickIsLive ? "运行中" : "未运行")
                    LabeledContent("触控板三指面板", value: appState.eventTapController.trackpadIsLive ? "运行中" : "未运行")
                    LabeledContent("设置文件") {
                        Text(appState.configStore.configFileURL.path)
                            .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                            .help(appState.configStore.configFileURL.path)
                    }
                    Button("刷新状态", action: appState.refreshWithFeedback)
                }
            }
            Section("鼠标与设备") {
                let mice = appState.detectedDevices
                LabeledContent {
                    Button("互换侧键", action: appState.swapSideButtons)
                } label: {
                    if mice.count > 1 {
                        Text("已连接 \(mice.count) 台外接鼠标")
                        Text(mice.map(\.productName).joined(separator: "、"))
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let mouse = mice.first {
                        Text(mouse.productName).fixedSize(horizontal: false, vertical: true)
                            .help(mouse.transport == .unknown ? "已连接" : "已连接 · \(mouse.transport.rawValue)")
                    } else {
                        Text("未连接外接鼠标")
                    }
                }
                Picker(selection: appState.preference(\.deviceScope)) {
                    ForEach(MouseDeviceScope.allCases) { Text($0.title).tag($0) }
                } label: {
                    Text("应用到")
                    if appState.config.preferences.deviceScope == .harpeAceOnly,
                       !mice.isEmpty, !appState.deviceGateDecision.allowsTap {
                        Text("鼠标增强已暂停。请仅连接龙鳞 Ace，或选「全部外接鼠标」。")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                PreferenceSlider(title: "鼠标长按时长", value: appState.preference(\.holdDelayMs),
                                 bounds: 200...800, step: 50, unit: " ms")
                PreferenceSlider(title: "触控板长按时长", value: appState.preference(\.trackpadHoldDelayMs),
                                 bounds: 200...800, step: 50, unit: " ms")
                Toggle("三指长按打开快捷面板", isOn: appState.preference(\.trackpadPanelEnabled))
                    .help("在触控板上用三指按住 \(appState.config.preferences.trackpadHoldDelayMs) 毫秒")
            }
            Section {
                LabeledContent("设置文件") {
                    Button("导入…", action: importConfigJSON)
                    Button("导出…", action: exportConfigJSON)
                    Button("恢复默认…", role: .destructive) { showingResetConfirm = true }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $diagnostics) { DeviceDiagnosticsView(appState: appState) }
        .toggleStyle(.switch)
        .onAppear(perform: appState.refreshLoginItem)
        .alert("恢复初始设置？", isPresented: $showingResetConfirm) {
            Button("取消", role: .cancel) {}
            Button("全部还原", role: .destructive, action: appState.resetAllSettings)
        } message: {
            Text("鼠标和手势、访达菜单、快捷面板、中转站、自定义动作和应用规则会恢复默认。剪贴板历史将关闭，内存记录会清空。存档、排除名单、常用语、AI 服务和文字 Skill 会保留。")
        }
    }

    private var loginItemRow: some View {
        let item = appState.loginItem
        return LabeledContent {
            if item.needsSettings {
                Button("打开登录项", action: appState.openLoginItemsSystemSettings)
            }
            Toggle("登录时启动", isOn: Binding(
                get: { appState.loginItem.isEnabled },
                set: appState.setLaunchAtLogin
            ))
            .labelsHidden()
            .disabled(appState.updatingLoginItem || item.status == .requiresApproval)
            .accessibilityValue(item.label)
        } label: {
            Text("登录时启动")
            if let failure = item.failure {
                Text(failure).foregroundStyle(.red).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let guidance = item.guidance {
                Text(guidance).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var accessibilityRow: some View {
        LabeledContent {
            if appState.mouseAccess == .missing && !appState.requestedAccess {
                Button("请求授权…", action: appState.requestMouseAccess)
                    .buttonStyle(.borderedProminent)
            }
            Button("打开系统设置", action: appState.openAccessibilitySystemSettings)
        } label: {
            Label("辅助功能 · \(appState.mouseAccess.label)", systemImage: "accessibility")
            if !appState.isAccessibilityTrusted {
                Text(accessibilityHint).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var applicationLocationRow: some View {
        LabeledContent {
            Button("在访达中显示", action: appState.revealRunningApplication)
        } label: {
            Text(appState.mouseAccess == .missing ? "列表中找不到 Mouseaim？点「＋」添加。" : "当前应用")
            Text(appState.runningApplicationURL.path)
                .textSelection(.enabled).font(.callout).lineLimit(2).truncationMode(.middle)
                .help(appState.runningApplicationURL.path)
        }
    }

    private var accessibilityHint: String {
        if #available(macOS 27.3, *) {
            return "在「系统与 App 保护覆盖」中为 Mouseaim 选择「控制整台 Mac 和所有 App」。"
        }
        return "在「隐私与安全 → 辅助功能」中允许 Mouseaim。"
    }

    private func exportConfigJSON() {
        let panel = NSSavePanel()
        panel.title = "导出 Mouseaim 配置"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Mouseaim-设置.json"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let data = try appState.configStore.exportJSONData(for: appState.config)
                try data.write(to: url, options: .atomic)
                appState.showToast("已导出配置到 \(url.lastPathComponent)")
            } catch {
                appState.showToast("导出失败：\(error.localizedDescription)")
            }
        }
    }

    private func importConfigJSON() {
        let panel = NSOpenPanel()
        panel.title = "导入 Mouseaim 配置"
        panel.allowedContentTypes = [.json]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let data = try Data(contentsOf: url)
                let imported = try appState.configStore.importJSONData(data)
                appState.config = imported
                appState.selectedSection = imported.preferences.lastSection
                appState.persistConfig(toast: "已导入配置")
            } catch {
                appState.showToast("导入失败：\(error.localizedDescription)")
            }
        }
    }
}

struct PreferenceSlider: View {
    let title: String
    @Binding var value: Int
    let bounds: ClosedRange<Double>
    var step: Double = 1
    let unit: String
    var sliderWidth: CGFloat = 238

    var body: some View {
        LabeledContent(title) {
            let amount = Binding(get: { Double(value) }, set: { value = Int($0.rounded()) })
            Group {
                // One tick per percentage point merges into a second track.
                if step == 1 {
                    Slider(value: amount, in: bounds)
                } else {
                    Slider(value: amount, in: bounds, step: step)
                }
            }
            .frame(maxWidth: sliderWidth)
            .accessibilityLabel(title)
            .accessibilityValue("\(value)\(unit)")
            Text("\(value)\(unit)").monospacedDigit().foregroundStyle(.secondary)
                .frame(width: unit == "%" ? 44 : 60, alignment: .trailing)
        }
    }
}

struct ScreenPermissionRow: View {
    @ObservedObject var appState: AppState

    var body: some View {
        LabeledContent {
            if !appState.screenCaptureAllowed {
                Button(appState.requestedScreenCapture ? "打开录屏设置" : "请求权限…",
                       action: appState.requestScreenCapture)
            }
        } label: {
            Label(appState.screenCaptureAllowed ? "截屏与录屏 · 已允许" : "截屏与录屏 · 未允许",
                  systemImage: "rectangle.dashed")
            if !appState.screenCaptureAllowed {
                Text("在「录屏与系统录音」中允许 Mouseaim，按系统提示重新打开应用。")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
