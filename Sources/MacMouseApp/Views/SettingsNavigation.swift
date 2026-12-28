import MacMouseCore
import SwiftUI

extension SettingsSection {
    // Keep the original ⌘1–9 shortcuts as related panes move together.
    var keyEquivalent: String {
        switch self {
        case .keys: "1"
        case .scroll: "2"
        case .panel: "3"
        case .menu: "4"
        case .library: "5"
        case .rules: "6"
        case .aiServices: "7"
        case .skills: "8"
        case .general: "9"
        case .basket, .clipboard, .capture, .recording: ""
        }
    }

    static let groups: [(title: String, panes: [Self])] = [
        ("鼠标", [.keys, .scroll, .panel, .rules]),
        ("效率工具", [.menu, .basket, .clipboard, .capture, .recording]),
        ("智能", [.aiServices, .skills]),
        ("系统", [.library, .general])
    ]

    static var navigationOrder: [Self] { groups.flatMap(\.panes) }

    var iconColor: Color {
        switch self {
        case .keys, .menu: .blue
        case .scroll: .blue
        case .panel, .skills: .indigo
        case .rules: .blue
        case .aiServices: .indigo
        case .basket: .orange
        case .clipboard: .green
        case .capture: .teal
        case .recording: .red
        case .library, .general: .gray
        }
    }

    private var topics: [String] {
        switch self {
        case .keys: ["侧键", "左键", "右键", "中键", "单击", "长按", "按住拖动", "向左拖动", "向右拖动", "录制快捷键", "桌面切换", "试用手势", "月光白"]
        case .scroll: ["滚轮", "滚动速度", "惯性", "反转方向", "平滑滚动", "试滚"]
        case .panel: ["工具栏", "圆盘", "长按唤出", "快捷指令", "按应用设置", "翻译", "识字", "OCR", "浏览器", "插件", "扩展"]
        case .rules: ["分应用", "应用手势", "滚动增强", "添加应用"]
        case .menu: ["Finder", "新建文件", "常用目录", "批量重命名", "菜单项", "访达扩展"]
        case .basket: ["双击右键", "收集", "拖动文件", "摇晃", "复制路径", "粘贴文件", "文件篮", "暂存篮", "网页图片", "分享", "压缩"]
        case .clipboard: ["剪贴板历史", "复制记录", "清空历史", "文字存档", "TXT", "明文", "隐私"]
        case .capture: ["框选", "截屏", "截图权限", "打码", "隐私截图", "图片存档", "贴图总览"]
        case .recording: ["录屏", "录屏权限", "区域录制", "视频存档", "GIF", "暂停录制"]
        case .aiServices: ["AI 面板", "模型", "Codex", "Grok", "CLI", "agy", "Antigravity", "推理强度"]
        case .skills: ["技能", "提示词", "整理口述", "快捷 Skill", "整理文段", "直接提问"]
        case .library: ["快捷键", "网址", "自定义动作", "新建动作"]
        case .general: ["辅助功能", "系统权限", "设备", "全部外接鼠标", "多台鼠标", "鼠标品牌", "按键映射", "互换侧键", "长按时长", "触控板双指长按", "双指点按", "辅助点按", "三指按住触控板", "三指长按", "登录时启动", "导入", "导出", "重置", "暂停"]
        }
    }

    static func results(for term: String) -> [(section: Self, context: String?)] {
        let query = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let direct = navigationOrder.filter { $0.title.localizedCaseInsensitiveContains(query) }
        let related = navigationOrder.compactMap { pane -> (Self, String?)? in
            guard !direct.contains(pane),
                  let topic = pane.topics.first(where: { $0.localizedCaseInsensitiveContains(query) }) else { return nil }
            return (pane, topic)
        }
        return direct.map { ($0, nil) } + related
    }
}

/// Keep pane identity consistent in the sidebar and its settings summary.
struct SettingsGlyph: View {
    let pane: SettingsSection
    var size: CGFloat = 20

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        Image(systemName: pane.symbolName)
            .font(.system(size: size * 0.56, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(pane.iconColor.gradient, in: shape)
            .overlay { shape.strokeBorder(.black.opacity(0.08), lineWidth: 0.5) }
            .accessibilityHidden(true)
    }
}

struct SettingsSidebar: View {
    @ObservedObject var appState: AppState
    @State private var query = ""

    private var filtering: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var results: [(section: SettingsSection, context: String?)] { SettingsSection.results(for: query) }

    private func choose(_ section: SettingsSection) {
        query = ""
        if section != appState.selectedSection { appState.selectSection(section) }
    }

    var body: some View {
        GeometryReader { space in
            sidebar(compact: space.size.height < 636)
        }
        .navigationSplitViewColumnWidth(min: SettingsWindowLayout.sidebarRange.lowerBound,
                                        ideal: SettingsWindowLayout.defaultSidebar,
                                        max: SettingsWindowLayout.sidebarRange.upperBound)
    }

    private func sidebar(compact: Bool) -> some View {
        VStack(spacing: 0) {
            ActionSearchField(text: $query, prompt: "搜索设置") {
                if let first = results.first { choose(first.section) }
            }
            .frame(height: 28)
            .padding(.horizontal, 13)
            .padding(.vertical, compact ? 3 : 7)

            List(selection: Binding<SettingsSection?>(
                get: { filtering ? nil : appState.selectedSection },
                set: { if let section = $0 { choose(section) } }
            )) {
                if filtering {
                    ForEach(results, id: \.section) { result in
                        row(result.section, context: result.context)
                    }
                } else {
                    ForEach(SettingsSection.groups, id: \.title) { group in
                        Section(group.title) {
                            ForEach(group.panes) { pane in
                                row(pane, showStatus: compact && pane == .general)
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .environment(\.defaultMinListRowHeight, compact ? 28 : 30)
            .overlay {
                if filtering && results.isEmpty {
                    Text("未找到设置").foregroundStyle(.secondary)
                }
            }
            .onChange(of: appState.selectedSection) { _, _ in query = "" }

            // At the minimum window height keep all 13 destinations visible.
            // The status moves into the General row and toolbar.
            if !compact {
                Divider().padding(.horizontal, 14)
                Button {
                    choose(.general)
                    appState.refreshPermissionsAndDevices()
                } label: {
                    HStack(spacing: 8) {
                        Circle().fill(indicator).frame(width: 7, height: 7)
                        Text(appState.enhancementSummary)
                            .font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("查看设备和授权状态")
                .padding(.horizontal, 17).padding(.vertical, 9)
            }
        }
    }

    private func row(_ pane: SettingsSection, context: String? = nil, showStatus: Bool = false) -> some View {
        HStack(spacing: 9) {
            SettingsGlyph(pane: pane)
            VStack(alignment: .leading, spacing: 2) {
                Text(pane.title).lineLimit(1)
                if let context { Text(context).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            if showStatus {
                Circle().fill(indicator).frame(width: 7, height: 7)
                    .accessibilityLabel(appState.enhancementSummary)
                    .help(appState.enhancementSummary)
            }
        }
        .contentShape(Rectangle())
        .tag(pane)
    }

    private var indicator: Color {
        switch appState.eventTapStatus {
        case .active: .green
        case .deviceDisconnected:
            appState.eventTapController.secondaryClickIsLive || appState.eventTapController.trackpadIsLive ? .green : .secondary
        case .inactive: .secondary
        default: .orange
        }
    }
}
