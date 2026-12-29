import MacMouseCore
import SwiftUI

struct OrganizerEditor: View {
    @ObservedObject var ai: AIWorkspace
    @Environment(\.dismiss) private var dismiss
    @State private var selectedSkill: UUID?
    @State private var preferences: OrganizerPreferences
    @State private var fast: Bool

    private let subjects = ["计算机科学", "软件工程", "人工智能", "数学", "物理学", "生物学", "医学", "经济学", "法学", "教育学", "心理学", "社会学", "文学", "设计学"]

    init(ai: AIWorkspace) {
        self.ai = ai
        let selected = ai.settings.organizeSelection
        _selectedSkill = State(initialValue: selected.id == AISkill.organizeSelection.id ? nil : selected.id)
        _preferences = State(initialValue: ai.settings.organizerPreferences ?? OrganizerPreferences())
        _fast = State(initialValue: ai.fastOrganizer)
    }

    private var skills: [AISkill] { ai.settings.skills.filter { $0.input == .selection } }
    private var error: String? { selectedSkill == nil ? preferences.validationError : nil }

    var body: some View {
        VStack(spacing: 0) {
            Text("整理文段").font(.title2.weight(.semibold))
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 14)
            Form {
                Section {
                    Picker("整理方式", selection: $selectedSkill) {
                        Text("内置整理").tag(UUID?.none)
                        if !skills.isEmpty { Divider() }
                        ForEach(skills) { skill in Text(skill.name).lineLimit(1).tag(Optional(skill.id)) }
                    }
                    if selectedSkill == nil {
                        Picker("整理服务", selection: $fast) {
                            Text("跟随默认服务").tag(false)
                            Text(ai.point("codex") == nil && !ai.scanning ? "Codex（不可用）" : "Codex · 快速")
                                .tag(true).disabled(ai.point("codex") == nil)
                        }
                        .help("快速模式优先使用指定的 Codex 模型。提前准备空会话，选文后才发送正文。")
                    } else if let skill = skills.first(where: { $0.id == selectedSkill }) {
                        LabeledContent("整理服务", value: ai.settings.services.first { $0.id == skill.serviceID }?.name ?? "默认服务")
                        LabeledContent("运行完成后", value: skill.output.rawValue)
                    }
                }
                if selectedSkill == nil {
                    Section {
                        Picker("写作风格", selection: $preferences.style) {
                            ForEach(OrganizerPreferences.Style.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        LabeledContent("学科或领域") {
                            HStack(spacing: 6) {
                                TextField("学科或领域", text: $preferences.discipline, prompt: Text("不限，或输入专业方向"))
                                    .labelsHidden().textFieldStyle(.roundedBorder)
                                Menu("常用学科", systemImage: "chevron.down.circle") {
                                    Button("不限") { preferences.discipline = "" }
                                    Divider()
                                    ForEach(subjects, id: \.self) { item in
                                        Button(item) { preferences.discipline = item }
                                    }
                                }
                                .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                .help("选择常用学科")
                            }.frame(width: 242)
                        }
                        Picker("详略", selection: $preferences.detail) {
                            ForEach(OrganizerPreferences.Detail.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.pickerStyle(.segmented).fixedSize()
                    }
                    Section {
                        TextEditor(text: $preferences.requirements)
                            .font(.body).frame(height: 76).scrollContentBackground(.hidden)
                            .accessibilityLabel("自定义要求")
                            .overlay(alignment: .topLeading) {
                                if preferences.requirements.isEmpty {
                                    Text("例如，面向同行评审，保留英文术语和引用编号。")
                                        .foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                            }
                    } header: { Text("自定义要求") } footer: {
                        Text("运行时，选文和写作要求会发送给所选服务。请勿填写密钥。")
                    }
                } else {
                    Section { Text("按所选 Skill 的提示词、发送方式和输出方式处理选文。可在「隐私与数据」中更改发送方式。") }
                }
            }.formStyle(.grouped)
            HStack {
                if let note = error ?? ai.message { Text(note).foregroundStyle(.red).lineLimit(2) }
                Spacer()
                Button("取消") { dismiss() }
                Button("保存", action: save).buttonStyle(.borderedProminent).disabled(error != nil)
            }.padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 520, height: selectedSkill == nil ? 520 : 318)
    }

    private func save() {
        guard error == nil else { return }
        let saved = ai.update { settings in
            settings.organizer = selectedSkill
            if selectedSkill == nil { settings.organizerPreferences = preferences.normalized }
        }
        guard saved else { return }
        if selectedSkill == nil && ai.fastOrganizer != fast { ai.fastOrganizer = fast }
        dismiss()
    }
}
