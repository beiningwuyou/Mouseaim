import MacMouseCore
import SwiftUI

struct AISkillsView: View {
    @ObservedObject var ai: AIWorkspace
    @State private var editor: AISkill?
    @State private var removal: AISkill?
    @State private var importError: String?
    @State private var localSkills: [URL] = []

    var body: some View {
        let sharedDefaults = ai.settings.skills.allSatisfy {
            $0.input == .selection && $0.output == .preview && $0.serviceID == nil
        }
        Form {
            Section {
                if !ai.settings.skills.isEmpty {
                    Picker("面板默认 Skill", selection: Binding(get: { ai.settings.preferredSkill?.id }, set: { newID in
                        ai.update { $0.favorite = newID }
                    })) {
                        ForEach(ai.settings.skills) { skill in Text(skill.name).lineLimit(1).tag(Optional(skill.id)) }
                    }
                }
                Picker("整理当前文段", selection: Binding(get: { ai.settings.organizer }, set: { id in
                    ai.update { $0.organizer = id }
                })) {
                    Text("精简为编程指令").tag(UUID?.none)
                    ForEach(ai.settings.skills.filter { $0.input == .selection }) { skill in
                        Text(skill.name).lineLimit(1).tag(Optional(skill.id))
                    }
                }
                if ai.settings.organizeSelection.id == AISkill.organizeSelection.id {
                    Picker("文段整理服务", selection: $ai.fastOrganizer) {
                        Text("跟随默认服务").tag(false)
                        Text(ai.point("codex") == nil && !ai.scanning ? "Codex（不可用）" : "Codex · 快速")
                            .tag(true).disabled(ai.point("codex") == nil)
                    }
                    .help("只用于内置文段整理。优先使用在「AI 服务」中指定的模型，否则自动选择可用的轻量模型。提前准备空会话，选文后才发送正文。")
                }
                LabeledContent(ai.suspendedSession == nil ? "AI 面板" : "草稿已保留") {
                    Button(ai.suspendedSession == nil ? "打开" : "返回面板") { ai.show() }
                        .accessibilityLabel(ai.suspendedSession == nil ? "打开 AI 面板" : "返回 AI 面板")
                }
            }
            Section {
                ForEach(ai.settings.skills) { skill in skillRow(skill, sharedDefaults: sharedDefaults) }
                if ai.settings.skills.isEmpty {
                    ContentUnavailableView("还没有 Skill", systemImage: "wand.and.stars",
                                           description: Text("新建一条提示词，或从示例开始。"))
                }
            } header: {
                HStack {
                    Text("快捷 Skill")
                    Spacer()
                    Menu("导入 Skill", systemImage: "square.and.arrow.down") {
                        Text("只导入文字说明，不执行脚本")
                        Divider()
                        ForEach(localSkills, id: \.self) { url in
                            Button(url.deletingLastPathComponent().lastPathComponent) {
                                guard AISkillImport.isLocalSkill(url) else {
                                    importError = "本机 Skill 已发生变化。请重新选择文件。"
                                    return
                                }
                                importSkill(url)
                            }
                        }
                        if !localSkills.isEmpty { Divider() }
                        Button("从文件选择…", action: selectSkill)
                    }.menuStyle(.borderlessButton).fixedSize().help("仅将 SKILL.md 正文导入为提示词，保存前请检查内容。")
                    Button("新建 Skill…", systemImage: "plus") { editor = AISkill() }.buttonStyle(.borderless)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(sharedDefaults && !ai.settings.skills.isEmpty
                         ? "选文会直接发给默认服务，结果在 AI 面板预览。"
                         : "选文会直接发给指定服务。剪贴板内容和手动输入需确认后发送。")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if AISkill.defaults.contains(where: { example in !ai.settings.skills.contains { $0.name == example.name } }) {
                        Button("添加缺少的示例") {
                            ai.update { value in
                                for var example in AISkill.defaults where !value.skills.contains(where: { $0.name == example.name }) {
                                    example.id = UUID()
                                    value.skills.append(example)
                                }
                            }
                        }.buttonStyle(.borderless)
                    }
                }
            }
            if let note = ai.message { Text(note).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
        .task { if ai.live { localSkills = await AISkillImport.installed() } }
        .alert("无法导入 Skill", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("好") { importError = nil }
        } message: { Text(importError ?? "") }
        .sheet(item: $editor) { skill in AISkillEditor(ai: ai, skill: skill) }
        .alert("删除「\(removal?.name ?? "")」？", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { item in
            Button("删除", role: .destructive) {
                ai.update { settings in
                    settings.skills.removeAll { $0.id == item.id }
                    if settings.favorite == item.id { settings.favorite = nil }
                    if settings.organizer == item.id { settings.organizer = nil }
                }
            }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("这会同时删除保存的提示词。") }
    }

    private func skillRow(_ skill: AISkill, sharedDefaults: Bool) -> some View {
        let service = ai.settings.services.first { $0.id == skill.serviceID }?.name ?? "默认服务"
        let summary = [skill.input.rawValue, skill.output.rawValue, service].joined(separator: "  ·  ")
        return HStack(spacing: 12) {
            Toggle("在快捷面板显示\(skill.name)", isOn: Binding(get: {
                skill.showInQuickPanel != false
            }, set: { enabled in
                ai.update { settings in
                    if let index = settings.skills.firstIndex(where: { $0.id == skill.id }) {
                        settings.skills[index].showInQuickPanel = enabled
                    }
                }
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
        picker.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/skills")
        picker.message = "选取 SKILL.md，仅提取正文作为提示词。请检查敏感信息和工具依赖后再保存。"
        picker.showsHiddenFiles = true
        guard picker.runModal() == .OK, let url = picker.url else { return }
        importSkill(url)
    }

    private func importSkill(_ url: URL) {
        guard url.lastPathComponent.lowercased() == "skill.md",
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 65536,
              let text = try? String(contentsOf: url, encoding: .utf8),
              let draft = AISkillImport.draft(text, fallback: url.deletingLastPathComponent().lastPathComponent) else {
            importError = "请选择 UTF-8 编码的 SKILL.md，提示词正文最多 16 KB。"
            return
        }
        importError = nil
        editor = draft
    }
}

enum AISkillImport {
    private static let roots = [".codex/skills", ".agents/skills"]

    /// Enumerate names and attributes only. Resolve neither arbitrary symlinks nor
    /// nested packages. Read the selected SKILL.md only when the user picks it.
    static func installed(home: URL = FileManager.default.homeDirectoryForCurrentUser) async -> [URL] {
        var found: [String: URL] = [:]
        for folder in roots {
            let root = home.appendingPathComponent(folder, isDirectory: true)
            guard trusted(root, type: .typeDirectory),
                  let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                              options: .skipsHiddenFiles) else { continue }
            for child in children.prefix(512) {
                let name = child.lastPathComponent
                guard found[name] == nil else { continue }
                let file = child.appendingPathComponent("SKILL.md")
                if isLocalSkill(file, home: home) { found[name] = file }
            }
        }
        return found.keys.sorted().compactMap { found[$0] }
    }

    static func isLocalSkill(_ file: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let child = file.deletingLastPathComponent()
        let root = child.deletingLastPathComponent()
        let name = child.lastPathComponent.lowercased()
        return file.lastPathComponent == "SKILL.md" &&
            roots.contains { home.appendingPathComponent($0).standardizedFileURL.path == root.standardizedFileURL.path } &&
            !name.hasPrefix(".") && name.rangeOfCharacter(from: .controlCharacters) == nil &&
            !["claude", "cc-switch", "ccswitch", "memmy"].contains(where: name.contains) &&
            trusted(root, type: .typeDirectory) && trusted(child, type: .typeDirectory) &&
            trusted(file, type: .typeRegular) && file.standardizedFileURL.path == file.resolvingSymlinksInPath().path
    }

    private static func trusted(_ url: URL, type: FileAttributeType) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == type,
              let uid = (attributes[.ownerAccountID] as? NSNumber)?.uint32Value, uid == getuid() || uid == 0,
              let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue, mode & 0o022 == 0 else { return false }
        guard type == .typeRegular else { return true }
        guard let size = (attributes[.size] as? NSNumber)?.intValue else { return false }
        return (1...16384).contains(size)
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

    private var isNew: Bool { !ai.settings.skills.contains { $0.id == skill.id } }
    private var duplicate: Bool {
        ai.settings.skills.contains { $0.id != skill.id && $0.name == skill.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isNew ? "新建 Skill" : "编辑 Skill").font(.title2.weight(.semibold)).padding([.horizontal, .top], 20)
            Form {
                Section {
                    TextField("名称", text: $skill.name, prompt: Text("例如，润色邮件"))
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
                    Picker("AI 服务", selection: $skill.serviceID) {
                        Text("跟随默认服务").tag(String?.none)
                        ForEach(ai.settings.services) { item in Text(item.name).tag(Optional(item.id)) }
                    }
                    Picker("输入来源", selection: $skill.input) {
                        ForEach(AISkill.Input.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                    }.onChange(of: skill.input) { _, new in
                        if new != .selection && skill.output == .replace { skill.output = .preview }
                    }
                    Picker("运行完成后", selection: $skill.output) {
                        ForEach(AISkill.Output.allCases, id: \.self) { item in
                            Text(item.rawValue).tag(item).disabled(item == .replace && skill.input != .selection)
                        }
                    }
                }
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
            }.formStyle(.grouped)
            HStack {
                if duplicate { Text("名称已使用").foregroundStyle(.red) }
                else if skill.name.count > 40 || skill.instruction.utf8.count > 16384 { Text("名称最多 40 字，提示词最多 16 KB。").foregroundStyle(.red) }
                else if let note = ai.message { Text(note).foregroundStyle(.red) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    skill.name = skill.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if ai.update({ settings in
                        if settings.organizer == skill.id && skill.input != .selection { settings.organizer = nil }
                        if let index = settings.skills.firstIndex(where: { $0.id == skill.id }) { settings.skills[index] = skill }
                        else { settings.skills.append(skill) }
                    }) { dismiss() }
                }.keyboardShortcut(.defaultAction).disabled(!skill.isValid || duplicate)
            }.padding([.horizontal, .bottom], 20)
        }.frame(width: 550, height: 570)
    }
}
