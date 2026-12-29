import MacMouseCore
import SwiftUI

extension SettingsSection {
    static let groups: [(title: String, panes: [Self])] = [
        ("鼠标", [.keys, .scroll, .panel, .rules]),
        ("效率工具", [.menu, .basket, .clipboard, .phrases, .capture, .recording]),
        ("智能", [.aiServices, .skills]),
        ("系统", [.library, .privacy, .general])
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
        case .phrases: .orange
        case .capture: .teal
        case .recording: .red
        case .privacy: .teal
        case .library, .general: .gray
        }
    }

    private var topics: [String] {
        switch self {
        case .keys: ["移动容差", "左键", "侧键", "右键", "中键", "单击", "长按", "长按后上滑", "中键上滑", "向上滑", "按住拖动", "向左拖动", "向右拖动", "桌面切换", "试用手势", "月光白"]
        case .scroll: ["滚轮", "滚动速度", "惯性", "反转方向", "平滑滚动", "试滚"]
        case .panel: ["工具栏", "圆盘", "贴图动作", "粘贴动作", "长按唤出", "快捷指令", "按应用设置", "翻译", "识字", "OCR", "浏览器", "插件", "扩展"]
        case .rules: ["继承", "应用标识符", "复制规则", "分应用", "应用手势", "滚动增强", "添加应用"]
        case .menu: ["Finder", "新建文件", "常用目录", "批量重命名", "菜单项", "访达扩展"]
        case .basket: ["双击右键", "收集来源", "收集", "拖动文件", "摇晃", "复制路径", "粘贴文件", "文件篮", "暂存篮", "网页图片", "图片页", "Pinterest", "原图", "商品图", "悬停预览", "网页摘录", "复制文本", "粘贴文本", "分享", "压缩"]
        case .phrases: ["常用 Prompt", "短语", "常用文本", "文本片段", "A 站", "开发指令", "模板", "快捷回复", "分类", "置顶", "拖动排序"]
        case .clipboard: ["剪贴板历史", "复制记录", "清空历史", "文字存档", "TXT", "明文", "隐私", "贴出剪贴板图片", "剪贴板贴图", "指针粘贴"]
        case .capture: ["框选", "截屏", "截图权限", "打码", "隐私截图", "图片存档", "贴图总览", "一键贴图", "滚轮缩放", "捏合", "缩放贴图", "放大", "缩小", "恢复原始大小"]
        case .recording: ["录屏", "恢复中断", "磁盘空间", "录屏权限", "区域录制", "视频存档", "GIF", "暂停录制", "帧率", "流畅", "高清", "节能"]
        case .aiServices: ["AI 面板", "模型", "Codex", "Grok", "CLI", "agy", "Antigravity", "推理强度"]
        case .skills: ["技能", "提示词", "本机处理", "系统操作", "去重", "提取链接", "待办清单", "JSON", "免代码", "邮件", "会议纪要", "整理口述", "快捷 Skill", "整理文段", "整理文稿", "写作风格", "学术", "技术文档", "学科", "编程指令", "直接提问", "精选 Skill", "模板", "从文件导入"] + AIPromptTemplate.catalog.map(\.name)
        case .library: ["网址", "自定义动作", "新建动作"]
        case .privacy: ["暂停记录", "排除应用", "敏感", "清理", "存储空间", "保留期限", "发送前确认", "隐私管理"]
        case .general: ["使用引导", "入门", "设备诊断", "按键编号", "触点", "辅助功能", "系统权限", "设备", "全部外接鼠标", "多台鼠标", "鼠标品牌", "按键映射", "互换侧键", "长按时长", "触控板双指长按", "双指点按", "辅助点按", "三指按住触控板", "三指长按", "登录时启动", "导入", "导出", "重置", "暂停"]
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
        if section == .keys, filtering,
           let topic = results.first(where: { $0.section == .keys })?.context,
           topic.contains("上滑") {
            appState.selectedButton = .middle
        }
        if section == .skills, filtering, let topic = results.first(where: { $0.section == .skills })?.context {
            switch topic {
            case "系统操作": appState.ai.skillCategory = .system
            case "本机处理", "去重", "提取链接", "待办清单", "JSON", "免代码": appState.ai.skillCategory = .local
            default: appState.ai.skillCategory = .prompt
            }
        }
        query = ""
        if section != appState.selectedSection { appState.selectSection(section) }
    }

    var body: some View {
        GeometryReader { space in
            sidebar(compact: space.size.height < 676)
        }
        .navigationSplitViewColumnWidth(min: SettingsWindowLayout.sidebarRange.lowerBound,
                                        ideal: SettingsWindowLayout.defaultSidebar,
                                        max: SettingsWindowLayout.sidebarRange.upperBound)
    }

    private func sidebar(compact: Bool) -> some View {
        VStack(spacing: 0) {
            ActionSearchField(text: $query, prompt: "搜索设置")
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

            // At the minimum window height keep all destinations visible.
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
