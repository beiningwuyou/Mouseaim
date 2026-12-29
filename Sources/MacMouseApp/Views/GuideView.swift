import AppKit
import MacMouseCore
import SwiftUI

enum GuideLaunch {
    static let completedKey = "guide.completed"
    static let deviceKey = "guide.device"

    static func isNew(store: ConfigStore, defaults: UserDefaults) -> Bool {
        !defaults.bool(forKey: completedKey)
            && defaults.object(forKey: SettingsLocation.key) == nil
            && !FileManager.default.fileExists(atPath: store.configFileURL.path)
    }
}

enum GuideDevice: String, CaseIterable {
    case mouse = "鼠标", pad = "触控板", both = "两者都用"
}

enum GuideProfile: String, CaseIterable {
    case unchanged = "保留当前布局", office = "日常办公", design = "设计创作", code = "程序开发", study = "学习研究", custom = "自定义"
    var tools: [String]? {
        switch self {
        case .unchanged, .custom: nil
        case .office: ["clipboard", "phrases", "organize", "translateObject", "commands", "quickSkills", "fullScreenshot"]
        case .design: ["fullScreenshot", "fullRecord", "clipboard", "pageOCR", "translateArea", "commands", "quickSkills", "phrases"]
        case .code: ["quickSkills", "phrases", "localSkill", "clipboard", "commands", "pageOCR", "translateObject"]
        case .study: ["translateObject", "pageOCR", "translateArea", "quickSkills", "phrases", "organize", "clipboard"]
        }
    }
    var symbol: String {
        switch self {
        case .unchanged: "circle.grid.2x2"
        case .office: "briefcase"
        case .design: "paintbrush"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .study: "books.vertical"
        case .custom: "slider.horizontal.3"
        }
    }
}

extension AppState {
    func presentGuideIfNeeded() {
        guard guidePending, finderSheet == nil else { return }
        showingGuide = true
    }

    func completeGuide(device: GuideDevice, profile: GuideProfile) {
        if let tools = profile.tools {
            config.sharedTools = tools
            config.usesAppPanels = false
            persistConfig()
            guard !saveFailed else { return }
        }
        navigationDefaults?.set(device.rawValue, forKey: GuideLaunch.deviceKey)
        if profile == .custom || profile.tools != nil {
            selectSection(.panel)
        } else if guidePending {
            selectSection(device == .pad ? .general : .keys)
        }
        showingGuide = false
    }

    func guideDismissed() {
        guard guidePending else { return }
        // Persist even when skipped. Skipping must not enable clipboard history on restart.
        if !FileManager.default.fileExists(atPath: configStore.configFileURL.path) { persistConfig() }
        if !saveFailed {
            navigationDefaults?.set(true, forKey: GuideLaunch.completedKey)
            guidePending = false
        }
    }
}

struct GuideView: View {
    enum Step: String, CaseIterable {
        case devices = "你常用哪种设备？"
        case permissions = "按需开启功能"
        case practice = "试试常用手势"
        case profile = "选一个快捷圆盘布局"

        var caption: String {
            switch self {
            case .devices: "根据你的设备调整练习内容。连接其他设备后，仍可随时切换使用。"
            case .permissions: "每项权限独立生效。可跳过此步，稍后在「通用」或「隐私与数据」调整。"
            case .practice: "在下方示例中练习默认手势，免授权。不会切换真实桌面、截屏或操作文件。"
            case .profile: "预设只调整共用圆盘。按键、应用规则和分应用布局都会保留。"
            }
        }
    }
    @ObservedObject var appState: AppState
    @ObservedObject private var history: ClipboardHistory
    @State private var step: Step
    @State private var device: GuideDevice
    @State private var profile: GuideProfile = .unchanged
    @State private var confirmReplace = false
    @State private var completed: Set<GuideLesson> = []

    init(appState: AppState, step: Step = .devices) {
        self.appState = appState
        self.history = appState.clipboardHistory
        _step = State(initialValue: step)
        _device = State(initialValue: GuideDevice(rawValue: appState.navigationDefaults?.string(forKey: GuideLaunch.deviceKey) ?? "") ?? .both)
    }

    private var index: Int { Step.allCases.firstIndex(of: step) ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "cursorarrow.click").foregroundStyle(.tint).font(.title3)
                Text("Mouseaim  ·  使用引导").font(.headline)
                Spacer()
                Text("\(index + 1) / \(Step.allCases.count)").monospacedDigit().foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    ForEach(Step.allCases.indices, id: \.self) { position in
                        Capsule().fill(position <= index ? Color.accentColor : Color.secondary.opacity(0.18))
                            .frame(width: 18, height: 4)
                    }
                }.accessibilityHidden(true)
            }
            Text(step.rawValue).font(.largeTitle.bold()).padding(.top, 22)
            Text(step.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 7)
            Group {
                switch step {
                case .devices: devices
                case .permissions: permissions
                case .practice: GuidePractice(appState: appState, device: device, completed: $completed)
                case .profile: profiles
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if appState.saveFailed {
                Text("设置未保存，请检查存储空间和权限后重试。").foregroundStyle(.red)
            }
            Divider()
            HStack {
                Button("跳过引导") { appState.showingGuide = false }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                Spacer()
                if index > 0 {
                    Button("上一步") { step = Step.allCases[index - 1] }
                }
                Button(step == .profile ? "完成" : "继续") {
                    if step != .profile { step = Step.allCases[index + 1] }
                    else if profile.tools != nil && (appState.config.usesAppPanels || appState.config.sharedTools != ActionCatalog.dailyToolIDs) {
                        confirmReplace = true
                    } else { appState.completeGuide(device: device, profile: profile) }
                }.buttonStyle(.borderedProminent)
            }.controlSize(.large).padding(.top, 16)
        }
        .padding(.horizontal, 28).padding(.vertical, 22)
        .frame(width: 616, height: 488)
        .alert("替换共用圆盘？", isPresented: $confirmReplace) {
            Button("取消", role: .cancel) {}
            Button("使用预设") { appState.completeGuide(device: device, profile: profile) }
        } message: {
            Text("切换到「\(profile.rawValue)」共用圆盘并替换当前共用布局。原有分应用布局将保留。")
        }
    }

    private var devices: some View {
        VStack(spacing: 20) {
            HStack(spacing: 12) {
                ForEach(GuideDevice.allCases, id: \.self) { option in
                    Button { device = option } label: {
                        VStack(spacing: 15) {
                            HStack(spacing: 4) {
                                if option != .pad { Image(systemName: "computermouse") }
                                if option != .mouse {
                                    RoundedRectangle(cornerRadius: 5).strokeBorder(lineWidth: 1.55)
                                        .frame(width: 42, height: 32)
                                        .overlay(alignment: .bottom) {
                                            Capsule().frame(width: 16, height: 1.3).padding(.bottom, 4)
                                        }
                                }
                            }.font(.system(size: 34, weight: .light)).frame(height: 42)
                            Text(option.rawValue).font(.headline)
                            Image(systemName: option == device ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(option == device ? Color.accentColor : .secondary.opacity(0.5))
                        }
                        .frame(maxWidth: .infinity).frame(height: 152)
                        .background(option == device ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 14))
                        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(option == device ? Color.accentColor : .secondary.opacity(0.15), lineWidth: option == device ? 2 : 1) }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(option == device ? .isSelected : [])
                }
            }
            Text(device == .mouse ? "长按中键打开快捷面板，按住右键再拖动框选。" :
                 (device == .pad ? "三指按住打开快捷面板，双指按住后拖动框选。" : "长按中键或在触控板上用三指按住，都能打开快捷面板。"))
                .foregroundStyle(.secondary)
        }
    }

    private var permissions: some View {
        VStack(spacing: 10) {
            permission("hand.tap", "全局手势", "通过辅助功能识别按键并执行动作。", appState.isAccessibilityTrusted) {
                if appState.mouseAccess == .missing && !appState.requestedAccess { appState.requestMouseAccess() }
                else { appState.openAccessibilitySystemSettings() }
            }
            Divider()
            permission("viewfinder", "截屏与录屏", "仅在截图、录屏和框选识字等操作时需要。", appState.screenCaptureAllowed) {
                appState.requestScreenCapture()
            }
            Divider()
            permission("folder", "访达扩展", "在访达右键菜单中使用文件工具。", appState.isFinderSyncEnabled) {
                appState.openExtensionSystemSettings()
            }
            Divider()
            HStack(spacing: 12) {
                permissionLabel("clipboard", "剪贴板历史", history.needsPermission
                                ? "请在系统设置中允许 Mouseaim 读取剪贴板。"
                                : "开启后记录新复制内容，退出清空。文字存档另行设置。")
                Spacer()
                Toggle("开启历史", isOn: appState.preference(\.clipboardHistoryEnabled)).labelsHidden().toggleStyle(.switch)
            }
        }
        .padding(.horizontal, 12)
    }

    private func permissionLabel(_ icon: String, _ title: String, _ caption: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(.tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(caption).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func permission(_ icon: String, _ title: String, _ caption: String, _ allowed: Bool,
                            _ request: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            permissionLabel(icon, title, caption)
            Spacer()
            if allowed { Label("已开启", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
            else { Button("设置…", action: request).accessibilityLabel("设置\(title)") }
        }
    }

    private var profiles: some View {
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: [.init(.flexible()), .init(.flexible())], spacing: 9) {
                ForEach(GuideProfile.allCases, id: \.self) { item in
                    Button { profile = item } label: {
                        HStack {
                            Image(systemName: item.symbol).foregroundStyle(.tint).frame(width: 24)
                            Text(item.rawValue)
                            Spacer()
                            Image(systemName: item == profile ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(item == profile ? Color.accentColor : .secondary.opacity(0.5))
                        }.padding(12)
                            .background(item == profile ? Color.accentColor.opacity(0.1) : Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 9))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(item == profile ? .isSelected : [])
                }
            }
            Text(profile.tools?.map { ActionCatalog.descriptor(for: $0, customActions: [:]).shortTitle }.joined(separator: " · ")
                 ?? (profile == .custom ? "完成后前往「快捷面板」自行设置，现有布局保持不变。" : "维持当前圆盘。之后可从「通用」重新打开使用引导。"))
                .font(.callout).foregroundStyle(.secondary).frame(minHeight: 32, alignment: .topLeading)
        }
    }
}
