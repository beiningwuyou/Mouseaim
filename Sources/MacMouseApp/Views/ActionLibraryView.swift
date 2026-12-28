import AppKit
import MacMouseCore
import SwiftUI
import UniformTypeIdentifiers

struct ActionLibraryView: View {
    @ObservedObject var appState: AppState
    @State private var query = ""
    @State private var showingNewCustom = false
    @State private var editing: CustomAction?
    @State private var assigning: ActionDescriptor?

    private var matching: [ActionDescriptor] {
        let custom = appState.config.customActions
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return ActionCatalog.assignableActionIDs(customActions: custom).compactMap { id in
            let item = ActionCatalog.descriptor(for: id, customActions: custom)
            return term.isEmpty || item.title.localizedCaseInsensitiveContains(term)
                || custom[id]?.target.localizedCaseInsensitiveContains(term) == true
                || id.localizedCaseInsensitiveContains(term) ? item : nil
        }
    }

    private enum Category: String, CaseIterable {
        case custom = "自定义"
        case system = "系统与窗口"
        case capture = "截图与录屏"
        case intelligence = "识字、翻译与 AI"
        case editing = "编辑与剪贴板"
        case browser = "浏览器"
        case files = "访达与文件"
    }

    private func group(for item: ActionDescriptor) -> Category {
        if appState.config.customActions[item.id] != nil { return .custom }
        switch item.id {
        case "screen", "snip", "record", "fullScreenshot", "fullRecord": return .capture
        case "organize", "quickSkills", "ai", "translateObject", "translateArea", "pageOCR": return .intelligence
        case "panel", "prev", "next", "mission", "expose", "desk", "search", "commands", "close": return .system
        case "translatePage", "back", "forward", "newtab", "restoreTab", "closeTab", "url", "refresh", "zoom": return .browser
        case "copy", "paste", "cut", "undo", "save", "all", "clipboard": return .editing
        default: return .files
        }
    }

    var body: some View {
        let items = matching
        let groups = Dictionary(grouping: items, by: group)
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                ActionSearchField(text: $query, prompt: "搜索动作或快捷键")
                    .frame(height: 28)
                Button("新建动作", systemImage: "plus") { showingNewCustom = true }
            }
            List {
                ForEach(Category.allCases, id: \.self) { category in
                    if let section = groups[category] {
                        Section(category.rawValue) {
                            ForEach(section) { item in
                                row(item)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .clipShape(.rect(cornerRadius: 12))
            .overlay {
                if items.isEmpty { ContentUnavailableView.search(text: query) }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .sheet(isPresented: $showingNewCustom) {
            CustomActionEditorSheet(appState: appState, existing: nil)
        }
        .sheet(item: $editing) { custom in
            CustomActionEditorSheet(appState: appState, existing: custom)
        }
        .sheet(item: $assigning) { item in
            ActionBindSheet(appState: appState, item: item)
        }
    }

    private func assignmentSummary(for id: String) -> String? {
        var positions = MouseBindingTarget.allCases
            .filter { $0.actionID(in: appState.config) == id }
            .map(\.title)
        for scene in FinderScene.allCases where appState.config.menuEntries(for: scene).contains(where: { $0.id == id && $0.enabled }) {
            positions.append("右键菜单 · \(scene.title)")
        }
        if appState.config.usesAppPanels {
            for context in PanelContext.allCases {
                let layout = appState.config.panelLayout(for: context)
                if layout.slots.contains(id) || layout.tools.contains(id) {
                    positions.append("快捷面板 · \(context.title)")
                }
            }
        } else if appState.config.sharedTools.contains(id) {
            positions.append("快捷面板")
        }
        guard let first = positions.first else { return nil }
        return positions.count == 1 ? first : "\(first)等 \(positions.count) 处"
    }

    private func row(_ item: ActionDescriptor) -> some View {
        let custom = appState.config.customActions[item.id]
        let assignment = assignmentSummary(for: item.id)
        let actionName = custom == nil ? "分配\(item.title)" : "编辑\(item.title)"
        return HStack(spacing: 12) {
            Button {
                if let custom { editing = custom } else { assigning = item }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: item.symbolName)
                        .foregroundStyle(assignment == nil ? Color.secondary : Color.accentColor)
                        .frame(width: 22)
                    Text(item.title).lineLimit(1)
                    Spacer(minLength: 12)
                    if let custom {
                        Text("\(custom.type.rawValue) · \(custom.target)")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "pencil").foregroundStyle(.secondary)
                    } else {
                        if let assignment {
                            Text(assignment)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(actionName)
            .accessibilityValue(assignment ?? "未分配")
            .help(actionName)
            if custom != nil {
                Button("分配…") { assigning = item }
                    .controlSize(.regular)
                    .accessibilityLabel("分配\(item.title)")
            }
        }
        .padding(.vertical, 1)
    }
}

private struct CustomActionEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var appState: AppState
    let existing: CustomAction?

    @State private var name: String
    @State private var type: CustomActionType
    @State private var target: String
    @State private var warning = ""
    @State private var showingRecorder = false
    @State private var choosingApp = false
    @State private var confirmingDelete = false

    init(appState: AppState, existing: CustomAction?) {
        self.appState = appState
        self.existing = existing
        _name = State(initialValue: existing?.name ?? "")
        _type = State(initialValue: existing?.type ?? .shortcut)
        _target = State(initialValue: existing?.target ?? "")
    }

    private var targetLabel: String {
        switch type {
        case .shortcut: return "快捷键"
        case .openURL: return "网址"
        case .appleShortcut: return "指令名称或标识符"
        case .openApp: return "应用"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(existing == nil ? "新建动作" : "编辑动作").font(.title3.bold())
            Form {
                TextField("名称", text: $name, prompt: Text("例如，打开项目"))
                Picker("执行方式", selection: $type) {
                    ForEach(CustomActionType.allCases) { t in
                        Label(t.rawValue, systemImage: t.symbolName).tag(t)
                    }
                }
                LabeledContent(targetLabel) {
                    HStack {
                        if type == .appleShortcut, UUID(uuidString: target) != nil {
                            Text(appState.shortcutLibrary.items.first(where: { $0.id == target })?.name ?? name)
                                .lineLimit(1).truncationMode(.middle)
                            Button("取消绑定") { target = "" }.controlSize(.small)
                        } else {
                            TextField(type.placeholder, text: $target).labelsHidden()
                        }
                        if type == .shortcut {
                            Button("录制…") { showingRecorder = true }
                        } else if type == .openApp {
                            Button("选择…") { choosingApp = true }
                        } else if type == .appleShortcut {
                            ShortcutBindingMenu(library: appState.shortcutLibrary) { item in
                                target = item.id
                                if name.isEmpty { name = item.name }
                            }
                            .task { appState.refreshShortcutLibrary() }
                        }
                    }
                }
            }
            Text(warning.isEmpty ? "保存后，可将动作分配给鼠标按键、访达菜单或快捷面板。" : warning)
                .foregroundStyle(warning.isEmpty ? Color.secondary : Color.red)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if existing != nil {
                    Button("删除…", role: .destructive) { confirmingDelete = true }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 465)
        .sheet(isPresented: $showingRecorder) {
            ShortcutRecorderSheet { combo in target = combo }
        }
        .fileImporter(isPresented: $choosingApp, allowedContentTypes: [.applicationBundle]) { result in
            do {
                let url = try result.get()
                target = Bundle(url: url)?.bundleIdentifier ?? url.deletingPathExtension().lastPathComponent
                if name.isEmpty { name = "打开" + url.deletingPathExtension().lastPathComponent }
            } catch { warning = error.localizedDescription }
        }
        .alert("删除此动作？", isPresented: $confirmingDelete) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                guard let existing else { return }
                appState.config.removeCustomAction(id: existing.id)
                appState.persistConfig(toast: "已删除动作与关联设置")
                dismiss()
            }
        } message: {
            Text("其他位置对此动作的分配也会移除。")
        }
    }

    private func save() {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !content.isEmpty else {
            warning = "请填写动作名称和\(targetLabel)。"
            return
        }
        if type == .shortcut && ShortcutParser.parse(content) == nil {
            warning = "无法识别此快捷键，请点按「录制…」重新输入。"
            return
        }
        let id = existing?.id ?? "user-\(UUID().uuidString)"
        appState.config.customActions[id] = CustomAction(id: id, name: title, type: type, target: content)
        appState.persistConfig(toast: "已保存「\(title)」")
        dismiss()
    }
}

private struct ActionBindSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var appState: AppState
    let item: ActionDescriptor
    @State private var target: MouseBindingTarget
    @State private var scene: FinderScene
    @State private var context: PanelContext
    @State private var slot: Int

    init(appState: AppState, item: ActionDescriptor) {
        self.appState = appState
        self.item = item
        let selected = MouseBindingTarget.allCases.first { $0.button == appState.selectedButton }
        _target = State(initialValue: item.id == "panel" ? .middleHold : selected ?? .middleClick)
        let scenes = Self.supportedScenes(for: item.id)
        _scene = State(initialValue: scenes.contains(appState.selectedScene) ? appState.selectedScene : scenes.first ?? .space)
        _context = State(initialValue: appState.selectedContext)
        _slot = State(initialValue: appState.selectedSlot)
    }

    private func assignButton() {
        target.assign(item.id, to: appState)
        dismiss()
    }

    private static func supportedScenes(for id: String) -> [FinderScene] {
        FinderScene.allCases.filter { scene in
            FinderMenuAvailability.isAvailable(actionID: id, in: scene, fileNames: ["A.md", "B.md"])
        }
    }

    var body: some View {
        let isPanel = item.id == "panel"
        VStack(alignment: .leading, spacing: 18) {
            Label(item.title, systemImage: item.symbolName).font(.title3.bold())
            HStack {
                if isPanel {
                    Text(target.title)
                    Spacer()
                } else {
                    Picker("按键与手势", selection: $target) {
                        ForEach(MouseBindingTarget.allCases) { Text($0.title).tag($0) }
                    }
                }
                let assigned = target.actionID(in: appState.config) == item.id
                Button(assigned ? "已分配" : "分配", action: assignButton)
                    .disabled(assigned)
            }
            if isPanel {
                Button("编辑快捷面板") {
                    appState.selectSection(.panel)
                    dismiss()
                }
            }
            if FinderMenuAvailability.isSupportedInFinderMenu(actionID: item.id, customActions: appState.config.customActions) {
                Divider()
                HStack {
                    Picker("右键菜单", selection: $scene) {
                        ForEach(Self.supportedScenes(for: item.id)) { Text($0.title).tag($0) }
                    }
                    let included = appState.config.menuEntries(for: scene).contains { $0.id == item.id }
                    Button(included ? "已添加" : "添加") {
                        guard !included else { return }
                        var entries = appState.config.menuEntries(for: scene)
                        entries.append(FinderMenuEntry(id: item.id))
                        appState.config.menu[scene] = entries
                        appState.persistConfig(toast: "已添加到「\(scene.title)」")
                        dismiss()
                    }
                    .disabled(included)
                }
            }
            if !isPanel && appState.config.usesAppPanels {
                Divider()
                HStack {
                    Picker("面板", selection: $context) {
                        ForEach(PanelContext.allCases) { Text($0.title).tag($0) }
                    }
                    Picker("位置", selection: $slot) {
                        ForEach(ActionCatalog.radialSlotNames.indices, id: \.self) {
                            Text(ActionCatalog.radialSlotNames[$0]).tag($0)
                        }
                    }.labelsHidden()
                    Button("分配") {
                        appState.config.assignPanelAction(item.id, to: slot, for: context)
                        appState.persistConfig(toast: "已更新\(context.title)面板")
                        dismiss()
                    }
                }
            }
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 445)
    }
}
