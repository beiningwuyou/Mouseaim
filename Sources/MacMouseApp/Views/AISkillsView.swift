import MacMouseCore
import SwiftUI

struct AISkillsView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var ai: AIWorkspace
    @State private var editor: AISkill?
    @State private var editingOrganizer = false
    @State private var removal: AISkill?
    @State private var importError: String?
    @State private var showGallery = false

    private var organizerSummary: String {
        let selected = ai.settings.organizeSelection
        guard selected.id == AISkill.organizeSelection.id else { return selected.name }
        let preferences = ai.settings.organizerPreferences ?? OrganizerPreferences()
        return [preferences.style.title, preferences.discipline, preferences.detail.title]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    enum Category: String, CaseIterable {
        case local = "本机处理", prompt = "AI 提示词", system = "系统操作"
    }
    private var category: Category { ai.skillCategory }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Skill 类型", selection: $ai.skillCategory) {
                ForEach(Category.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 410)
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)

            Form {
                switch category {
                case .local: localSection
                case .prompt: promptSection
                case .system: SystemSkillsView(appState: appState)
                }
                if category != .system, let note = ai.message { Text(note).foregroundStyle(.red) }
                if ai.suspendedSession != nil {
                    Button("返回面板", systemImage: "arrow.uturn.backward") { ai.show() }
                }
            }
            .id(category)
            .formStyle(.grouped)
        }
        .sheet(isPresented: $showGallery) { AIPromptGallery(ai: ai) }
        .alert("无法导入 Skill", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("好") { importError = nil }
        } message: { Text(importError ?? "") }
        .sheet(isPresented: $editingOrganizer) { OrganizerEditor(ai: ai) }
        .sheet(item: $editor) { skill in AISkillEditor(ai: ai, skill: skill) }
        .alert("删除「\(removal?.name ?? "")」？", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { item in
            Button("删除", role: .destructive) { ai.update { $0.removeSkill(item) } }
            Button("取消", role: .cancel) {}
        } message: { item in Text(item.isLocal ? "将删除这组处理步骤，原文保持不变。" : "这会同时删除保存的提示词。") }
    }

    @ViewBuilder private var localSection: some View {
        Section {
            Picker("「本机处理」动作", selection: Binding(get: { ai.settings.pinnedLocalSkill?.id }, set: { id in
                ai.update { $0.pinnedLocalID = id }
            })) {
                Text("每次选择").tag(UUID?.none)
                ForEach(ai.settings.localSkills.filter { $0.showInQuickPanel != false }) { skill in
                    Text(skill.name).lineLimit(1).tag(Optional(skill.id))
                }
            }
        } footer: {
            Text("将「本机处理」分配到圆盘或鼠标按键后，可在这里指定直接运行的 Skill。")
                .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        Section {
            ForEach(ai.settings.localSkills) { skill in skillRow(skill, sharedDefaults: false) }
            if ai.settings.localSkills.isEmpty {
                ContentUnavailableView("还没有本机 Skill", systemImage: "list.number",
                                       description: Text("组合一个或多个文字处理步骤，或添加内置示例。"))
            }
        } header: {
            HStack {
                Text("快捷 Skill")
                Spacer()
                Button("新建本机 Skill…", systemImage: "plus") {
                    editor = AISkill(operations: [.trimLines])
                }.buttonStyle(.borderless)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("勾选后可从「快捷 Skill」调用。文字只在本机处理，不需要 AI 服务。")
                restoreExamples(AISkill.localDefaults, in: ai.settings.localSkills)
            }.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var promptSection: some View {
        let sharedDefaults = ai.settings.skills.allSatisfy {
            $0.input == .selection && $0.output == .preview && $0.serviceID == nil && $0.sending == .direct
        }
        Section {
            if !ai.settings.skills.isEmpty {
                Picker("面板默认 Skill", selection: Binding(get: { ai.settings.preferredSkill?.id }, set: { newID in
                    ai.update { $0.favorite = newID }
                })) {
                    ForEach(ai.settings.skills) { skill in Text(skill.name).lineLimit(1).tag(Optional(skill.id)) }
                }
            }
            LabeledContent("整理文段") {
                Text(organizerSummary).lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary)
                Button("设置…") { editingOrganizer = true }.accessibilityLabel("设置整理文段")
            }
            if ai.suspendedSession == nil {
                LabeledContent("AI 面板") {
                    Button("打开") { ai.show() }.accessibilityLabel("打开 AI 面板")
                }
            }
        }
        Section {
            ForEach(ai.settings.skills) { skill in skillRow(skill, sharedDefaults: sharedDefaults) }
            if ai.settings.skills.isEmpty {
                ContentUnavailableView("还没有 Skill", systemImage: "wand.and.stars",
                                       description: Text("点「精选 Skill」查看选文和结果示例，或新建提示词。"))
            }
        } header: {
            HStack {
                Text("快捷 Skill")
                Spacer()
                Button("精选 Skill…", systemImage: "sparkles") { showGallery = true }
                    .buttonStyle(.borderless).help("按使用场景浏览模板和结果示例")
                Button("从文件导入…", systemImage: "square.and.arrow.down", action: selectSkill)
                    .buttonStyle(.borderless).help("手动选择 SKILL.md，只导入提示词正文")
                Button("新建 Skill…", systemImage: "plus") { editor = AISkill() }.buttonStyle(.borderless)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(sharedDefaults && !ai.settings.skills.isEmpty
                     ? "选文会直接发给默认服务，结果在 AI 面板预览。"
                     : "可为每个选文 Skill 选择发送方式。剪贴板和手动输入需确认后发送。")
                    .fixedSize(horizontal: false, vertical: true)
                Text("在「精选 Skill」中查看选文示例，勾选的项目可从快捷菜单调用。")
            }.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func restoreExamples(_ examples: [AISkill], in saved: [AISkill]) -> some View {
        let missing = examples.filter { example in !saved.contains { $0.name == example.name } }
        if !missing.isEmpty {
            Button("添加缺少的示例") {
                ai.update { value in
                    for var example in missing {
                        example.id = UUID()
                        value.saveSkill(example)
                    }
                }
            }.buttonStyle(.borderless)
        }
    }

    private func skillRow(_ skill: AISkill, sharedDefaults: Bool) -> some View {
        let service = ai.settings.services.first { $0.id == skill.serviceID }?.name ?? "默认服务"
        let steps = skill.operations?.map(\.title).joined(separator: " → ")
        let summary = (steps.map { [skill.input.rawValue, $0, skill.output.rawValue] }
            ?? [skill.input.rawValue, skill.sending.rawValue, skill.output.rawValue, service]).joined(separator: "  ·  ")
        return HStack(spacing: 12) {
            Toggle("在快捷面板显示\(skill.name)", isOn: Binding(get: {
                skill.showInQuickPanel != false
            }, set: { enabled in
                var edited = skill
                edited.showInQuickPanel = enabled
                ai.update { $0.saveSkill(edited) }
            })).toggleStyle(.checkbox).labelsHidden().help("在快捷面板中显示「\(skill.name)」")
            Button { editor = skill } label: {
                HStack(spacing: 12) {
                    Image(systemName: skill.symbol).font(.title3).foregroundStyle(.tint).frame(width: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(skill.name).fontWeight(.medium).lineLimit(1)
                        if !sharedDefaults {
                            Text(summary).foregroundStyle(.secondary).font(.callout).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
                .help("编辑「\(skill.name)」\n\(summary)")
                .accessibilityLabel("编辑「\(skill.name)」")
                .accessibilityValue(summary)
            Menu {
                Button("编辑…", systemImage: "pencil") { editor = skill }
                Button("试用…", systemImage: "play") { ai.show(skill: skill) }
                    .help("打开面板预览输入，确认后再运行")
                Button("创建副本", systemImage: "plus.square.on.square") {
                    var copy = skill
                    copy.id = UUID()
                    copy.name = String(skill.name.prefix(37)) + " 副本"
                    editor = copy
                }
                Divider()
                Button("删除…", systemImage: "trash", role: .destructive) { removal = skill }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).frame(width: 28, height: 28)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("\(skill.name) 的更多操作").help("编辑、试用、创建副本或删除")
        }.padding(.vertical, 3)
    }

    private func selectSkill() {
        let picker = NSOpenPanel()
        picker.title = "从文件导入 Skill"
        picker.message = "选取 SKILL.md，仅提取正文作为提示词。请检查敏感信息和工具依赖后再保存。"
        picker.showsHiddenFiles = true
        guard picker.runModal() == .OK, let url = picker.url else { return }
        guard let draft = AISkillImport.draft(from: url) else {
            importError = "请选择 UTF-8 编码的 SKILL.md 文件。文件限 64 KB，提示词正文限 16 KB。"
            return
        }
        importError = nil
        editor = draft
    }
}

enum AISkillImport {
    // Only open a file explicitly picked by the user. Do not enumerate agent directories.
    static func draft(from url: URL) -> AISkill? {
        guard url.isFileURL, url.lastPathComponent.lowercased() == "skill.md",
              let info = try? FileManager.default.attributesOfItem(atPath: url.path),
              info[.type] as? FileAttributeType == .typeRegular,
              let size = info[.size] as? Int, (1...65536).contains(size),
              let data = try? Data(contentsOf: url), data.count <= 65536,
              let text = String(data: data, encoding: .utf8) else { return nil }
        return draft(text, fallback: url.deletingLastPathComponent().lastPathComponent)
    }

    static func draft(_ text: String, fallback: String) -> AISkill? {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var name = fallback
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") {
            if let field = lines[1..<end].first(where: { $0.hasPrefix("name:") }) {
                name = String(field.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            }
            lines.removeFirst(end + 1)
        }
        var item = AISkill()
        item.name = String(name.prefix(40))
        item.instruction = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.instruction.utf8.contains(0), item.isValid else { return nil }
        return item
    }
}

struct AISkillEditor: View {
    @ObservedObject var ai: AIWorkspace
    @State var skill: AISkill
    @Environment(\.dismiss) private var dismiss
    private func iconName(_ symbol: String) -> String {
        switch symbol {
        case "wand.and.stars": "魔法棒"
        case "list.bullet": "项目列表"
        case "character.bubble": "文字气泡"
        case "checklist": "待办清单"
        case "text.quote": "引文"
        case "envelope": "信封"
        case "chevron.left.forwardslash.chevron.right": "代码"
        case "pencil.line": "书写"
        default: "自定义图标"
        }
    }

    private var isNew: Bool { !ai.settings.panelSkills.contains { $0.id == skill.id } }
    private var offersModelChoice: Bool {
        ai.settings.codexSpeedPreferred == true &&
        ai.settings.service(for: skill, available: ai.available) == "codex"
    }
    private var duplicate: Bool {
        ai.settings.panelSkills.contains { $0.isLocal == skill.isLocal && $0.id != skill.id && $0.name == skill.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(skill.isLocal ? (isNew ? "新建本机 Skill" : "编辑本机 Skill") : (isNew ? "新建 Skill" : "编辑 Skill")).font(.title2.weight(.semibold)).padding([.horizontal, .top], 20)
            Form {
                Section {
                    TextField("名称", text: $skill.name, prompt: Text(skill.isLocal ? "例如，整理名单" : "例如，润色邮件"))
                    LabeledContent("图标") {
                        HStack(spacing: 8) {
                            ForEach(AISkill.symbols, id: \.self) { symbol in
                                Button { skill.symbol = symbol } label: {
                                    Image(systemName: symbol).frame(width: 32, height: 30)
                                        .background(symbol == skill.symbol ? Color.accentColor.opacity(0.14) : .clear,
                                                    in: RoundedRectangle(cornerRadius: 7))
                                        .overlay {
                                            if symbol == skill.symbol {
                                                RoundedRectangle(cornerRadius: 7)
                                                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                        .foregroundStyle(symbol == skill.symbol ? Color.accentColor : Color.secondary)
                                }
                                .buttonStyle(.plain)
                                .help(iconName(symbol))
                                .accessibilityLabel(iconName(symbol))
                                .accessibilityAddTraits(symbol == skill.symbol ? .isSelected : [])
                            }
                        }
                    }
                    if !skill.isLocal {
                        Picker("AI 服务", selection: $skill.serviceID) {
                            Text("跟随默认服务").tag(String?.none)
                            ForEach(ai.settings.services) { item in Text(item.name).tag(Optional(item.id)) }
                        }
                        if offersModelChoice {
                            Toggle("优先使用高能力模型", isOn: Binding(
                                get: { skill.prefersCapableCodex == true },
                                set: { skill.prefersCapableCodex = $0 ? true : nil }
                            )).help("仅在 Codex 速度优先模式生效。高能力模型不可用时，沿用日常模型。")
                        }
                    }
                    Picker("输入来源", selection: $skill.input) {
                        ForEach(AISkill.Input.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                    }.onChange(of: skill.input) { _, new in
                        if new != .selection && skill.output == .replace { skill.output = .preview }
                        if new != .selection { skill.sendMode = .confirm }
                    }
                    if !skill.isLocal {
                        Picker("发送方式", selection: Binding(get: { skill.sending }, set: { skill.sendMode = $0 })) {
                            ForEach(AISkill.SendMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .disabled(skill.input != .selection)
                        .help("直接执行仅适用于从快捷面板主动触发的选文。剪贴板和手动输入需确认后发送。")
                    }
                    Picker("运行完成后", selection: $skill.output) {
                        ForEach(AISkill.Output.allCases, id: \.self) { item in
                            Text(item.rawValue).tag(item).disabled(item == .replace && skill.input != .selection)
                        }
                    }
                }
                if skill.isLocal {
                    LocalStepsEditor(skill: $skill)
                } else {
                    Section {
                        TextEditor(text: $skill.instruction)
                            .font(.body).frame(height: 108).scrollContentBackground(.hidden)
                            .accessibilityLabel("提示词")
                    } header: {
                        HStack {
                            Text("提示词")
                            Spacer()
                            Button("追加 {{input}}") { skill.instruction += AISkill.placeholder }.buttonStyle(.borderless)
                        }
                    } footer: {
                        Text("省略 {{input}} 时，输入会附在末尾。请勿保存密码或密钥。")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.formStyle(.grouped)
            HStack {
                if duplicate { Text("名称已使用").foregroundStyle(.red) }
                else if skill.name.count > 40 { Text("名称最多 40 字。").foregroundStyle(.red) }
                else if skill.instruction.utf8.count > 16384 { Text("提示词最多 16 KB。").foregroundStyle(.red) }
                else if let note = ai.message { Text(note).foregroundStyle(.red) }
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    skill.name = skill.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if ai.update({ $0.saveSkill(skill) }) { dismiss() }
                }.buttonStyle(.borderedProminent).disabled(!skill.isValid || duplicate)
            }.padding([.horizontal, .bottom], 20)
        }.frame(width: 550, height: skill.isLocal || offersModelChoice ? 640 : 600)
    }
}
