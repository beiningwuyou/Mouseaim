import MacMouseCore
import SwiftUI

struct SystemSkillsView: View {
    @ObservedObject var appState: AppState
    @State private var creating = false
    @State private var editing: CustomAction?

    var body: some View {
        let config = appState.config
        let custom = config.customActions.keys
            .filter(config.supportsSystemSkill)
            .compactMap { config.customActions[$0] }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let selected = Set(config.systemSkillIDs)
        Section {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(MacMouseConfiguration.systemSkillBuiltIns.filter(config.supportsSystemSkill), id: \.self) { id in
                    toggle(id, selected: selected)
                }
            }
        } header: {
            Text("内置操作")
        } footer: {
            Text("勾选的操作按加入顺序显示在「快捷 Skill」中。点选后直接执行，无需配置 AI 服务。")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }

        Section {
            if custom.isEmpty {
                Text("可添加打开应用、打开网址或运行系统快捷指令的动作。")
                    .foregroundStyle(.secondary)
            }
            ForEach(custom) { action in
                HStack(spacing: 12) {
                    toggle(action.id, selected: selected)
                    Text(action.type.rawValue)
                        .foregroundStyle(.secondary).lineLimit(1)
                    Button("编辑…") { editing = action }
                        .accessibilityLabel("编辑动作「\(action.name)」")
                }
            }
        } header: {
            HStack {
                Text("自定义动作")
                Spacer()
                Button("新建动作…", systemImage: "plus") { creating = true }
                    .buttonStyle(.borderless)
            }
        } footer: {
            if !custom.isEmpty {
                Text("取消勾选会保留动作库中的原动作和其他按键分配。")
            }
        }
        .sheet(isPresented: $creating) {
            CustomActionEditorSheet(appState: appState, existing: nil, forSystemSkills: true)
        }
        .sheet(item: $editing) { action in
            CustomActionEditorSheet(appState: appState, existing: action, forSystemSkills: true)
        }
    }

    private func toggle(_ id: String, selected: Set<String>) -> some View {
        let item = ActionCatalog.descriptor(for: id, customActions: appState.config.customActions)
        return Toggle(isOn: Binding(get: {
            selected.contains(id)
        }, set: { enabled in
            if enabled { appState.config.systemSkillIDs.append(id) }
            else { appState.config.systemSkillIDs.removeAll { $0 == id } }
            appState.persistConfig()
        })) {
            HStack(spacing: 8) {
                Image(systemName: item.symbolName).foregroundStyle(.tint).frame(width: 22)
                Text(item.title).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .contentShape(Rectangle())
        }
        .toggleStyle(.checkbox)
        .help("在「快捷 Skill」中显示「\(item.title)」")
        .accessibilityLabel("在快捷 Skill 中显示\(item.title)")
    }
}
