import MacMouseCore
import SwiftUI

struct AIServicesView: View {
    @ObservedObject var ai: AIWorkspace
    @State private var editor: AIPoint?
    @State private var test: AIPoint?

    var body: some View {
        Form {
            Section {
                Picker("默认服务", selection: Binding(get: { ai.settings.defaultService ?? "" }, set: { id in
                    ai.update { $0.defaultService = id }
                })) {
                    if ai.settings.defaultService == nil { Text("未选择").tag("") }
                    ForEach(ai.settings.services) { item in
                        let found = ai.point(item.id) != nil
                        Text(item.name + (found ? "" : "（不可用）")).tag(item.id).disabled(!found)
                    }
                }.disabled(ai.available.isEmpty || ai.scanning)
                LabeledContent(ai.suspendedSession == nil ? "AI 面板" : "草稿已保留") {
                    Button(ai.suspendedSession == nil ? "打开" : "返回面板") { ai.show() }
                        .accessibilityLabel(ai.suspendedSession == nil ? "打开 AI 面板" : "返回 AI 面板")
                }
            } footer: {
                Text("可在「隐私与数据」中为整理文段和各个 Skill 设置发送前确认。")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                ForEach(ai.settings.services) { item in serviceRow(item) }
                if !ai.otherTools.isEmpty {
                    LabeledContent("其他命令") {
                        Text(ai.otherTools.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: "、"))
                            .lineLimit(2).foregroundStyle(.secondary).help(ai.otherTools.joined(separator: "\n"))
                    }
                }
            } header: {
                HStack {
                    Text("本机命令行工具")
                    Spacer()
                    if ai.scanning { ProgressView().controlSize(.small) }
                    Button("添加 CLI…", systemImage: "plus") {
                        if let url = AIServiceEditor.selectExecutable(custom: true, name: "") {
                            editor = AIPoint(id: "local-" + UUID().uuidString, name: url.lastPathComponent, path: url.path)
                        }
                    }
                    Button("重新检测", systemImage: "arrow.clockwise", action: ai.refresh)
                        .labelStyle(.iconOnly)
                        .help("重新检测本机 CLI，仅查看版本、参数和模型配置")
                        .accessibilityHint("仅读取本机 CLI 的版本、参数和模型配置")
                }.buttonStyle(.borderless).disabled(ai.scanning || ai.checking != nil)
            }
            Section {
                DisclosureGroup {
                    Text("Mouseaim 不保存密钥或对话。复制结果遵循剪贴板设置，服务商管理云端记录。")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } label: {
                    Label("数据与隐私", systemImage: "lock.shield")
                }
            } footer: {
                Text("CLI 可能将输入和提示词发送到云端。")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let note = ai.message { Text(note).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
        .sheet(item: $editor) { item in AIServiceEditor(ai: ai, item: item) }
        .alert("通过 \(test?.name ?? "CLI") 测试连接？", isPresented: Binding(get: { test != nil }, set: { if !$0 { test = nil } }), presenting: test) { item in
            Button("发送测试") { ai.check(item.id) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("将发送「只回复 OK」。这会使用当前 CLI 账号，可能消耗少量额度。") }
    }

    private func serviceRow(_ item: AIPoint) -> some View {
        let found = ai.point(item.id)
        let enabled = !ai.settings.disabled.contains(item.id)
        let busy = ai.scanning || ai.checking != nil
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 12) {
                Button {
                    editor = found ?? item
                } label: {
                    HStack(spacing: 12) {
                        Circle().frame(width: 7, height: 7)
                            .foregroundStyle(found != nil && enabled ? Color.green : Color.secondary)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text(item.name).fontWeight(.medium).lineLimit(1)
                                if let found, !found.version.isEmpty {
                                    Text(found.version).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Text(status(found, enabled: enabled))
                                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(busy)
                .help("设置 \(item.name) 的模型、推理强度和路径")
                if ai.checking == item.id {
                    ProgressView().controlSize(.small)
                    Button("停止", action: ai.stopCheck)
                } else {
                    Menu {
                        Button("设置…", systemImage: "slider.horizontal.3") { editor = found ?? item }
                        Button("测试连接…", systemImage: "network") { test = item }
                            .disabled(!enabled || found == nil)
                        if AIPoint.isCustom(item.id) {
                            Divider()
                            Button("移除服务", systemImage: "minus.circle", role: .destructive) {
                                ai.removeCustomService(item.id)
                            }.help("保留本机程序")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3).frame(width: 28, height: 28)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .disabled(busy).accessibilityLabel("\(item.name) 的更多操作").help("设置或测试连接")
                }
            }
            if let result = ai.checkResults[item.id] {
                Text(result).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 19)
            }
        }
        .padding(.vertical, 3)
    }

    private func status(_ point: AIPoint?, enabled: Bool) -> String {
        guard enabled else { return "已停用" }
        guard let point else { return ai.scanning ? "检测中…" : "未检测到兼容版本" }
        return [point.model.isEmpty ? "CLI 默认模型" : point.model, point.effort]
            .filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }
}

struct AIServiceEditor: View {
    @ObservedObject var ai: AIWorkspace
    let item: AIPoint
    @Environment(\.dismiss) private var dismiss
    @State private var path = ""
    @State private var model = ""
    @State private var effort = ""
    @State private var speed = false
    @State private var enabled = true
    @State private var makeDefault = false
    @State private var saving = false
    @State private var loading = false
    @State private var errorMessage: String?
    private var cleanModel: String { model.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var prioritizesSpeed: Bool { item.id == "codex" && speed }
    private var custom: Bool { AIPoint.isCustom(item.id) }
    private var choices: [AIModelChoice] { ai.catalog.choices[item.id] ?? [] }
    private var levels: [String] { ai.catalog.levels(service: item.id, model: cleanModel) }
    private var modelHint: String {
        item.id == "codex" && !ai.catalog.codexModel.isEmpty ? "默认 · " + ai.catalog.codexModel : "CLI 默认模型"
    }
    private var effortHint: String {
        let catalog = ai.catalog
        if item.id == "codex", cleanModel.isEmpty || cleanModel == catalog.codexModel,
           levels.contains(catalog.codexEffort) { return "默认 · " + catalog.codexEffort }
        return "CLI 默认"
    }

    static func selectExecutable(custom: Bool, name: String) -> URL? {
        let picker = NSOpenPanel()
        picker.resolvesAliases = false
        picker.showsHiddenFiles = true
        picker.message = custom
            ? "选择受信任的本机命令行程序。须支持从标准输入读取文字，并将结果写入标准输出。"
            : "选择受信任的 \(name) 可执行文件。保存时会运行版本与帮助检查。"
        return picker.runModal() == .OK ? picker.url : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(item.name).font(.title2.weight(.semibold)).lineLimit(1).padding([.horizontal, .top], 21)
            Form {
                Section {
                    Toggle("启用服务", isOn: $enabled)
                    Toggle("设为默认服务", isOn: $makeDefault)
                        .disabled(!enabled || ai.settings.defaultService == item.id)
                    if item.id == "codex" {
                        Toggle("速度优先", isOn: $speed)
                            .disabled(!enabled)
                            .onChange(of: speed) { errorMessage = nil }
                    }
                    if prioritizesSpeed {
                        if let fast = ai.catalog.fastCodex {
                            LabeledContent("日常模型", value: fast.model)
                                .lineLimit(1).truncationMode(.middle).help(fast.model)
                            if let capable = ai.catalog.capableCodex {
                                LabeledContent("高能力模型", value: capable.model)
                                LabeledContent("推理强度", value: fast.effort == capable.effort
                                    ? fast.effort + "（最低）" : "各自最低档")
                            } else {
                                LabeledContent("推理强度", value: fast.effort + "（最低）")
                            }
                        } else {
                            Text("暂无可用的轻量模型，将沿用手动选择或 CLI 默认设置。")
                                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        modelSelection.disabled(!enabled || loading)
                        Picker("推理强度", selection: $effort) {
                            Text(effortHint).tag("")
                            ForEach(levels, id: \.self) { level in Text(level).tag(level) }
                            if !effort.isEmpty && !levels.contains(effort) {
                                Text(effort + "（需重新选择）").tag(effort)
                            }
                        }
                        .disabled(!enabled)
                    }
                } footer: {
                    Text(notes).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                Section("可执行文件") {
                    Text(displayPath)
                        .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        .lineLimit(1).truncationMode(.middle).help(displayPath)
                    HStack {
                        if !custom { Button("自动检测") { path = "" }.disabled(path.isEmpty) }
                        Spacer()
                        Button("选择文件…") {
                            if let url = Self.selectExecutable(custom: custom, name: item.id) { path = url.path }
                        }
                    }
                }
            }.formStyle(.grouped)
            if let errorMessage { Text(errorMessage).foregroundStyle(.red).padding(.horizontal, 20) }
            HStack {
                if saving || loading { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消") { dismiss() }
                Button("保存", action: save).buttonStyle(.borderedProminent).disabled(loading)
            }.padding(18)
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .frame(width: 510, height: item.id == "codex" ? 520 : 455)
        .onAppear {
            path = ai.settings.paths[item.id] ?? (custom ? item.path : "")
            model = ai.settings.models[item.id] ?? ""
            effort = ai.settings.efforts?[item.id] ?? ""
            speed = ai.settings.codexSpeedPreferred == true
            enabled = !ai.settings.disabled.contains(item.id)
            makeDefault = ai.settings.defaultService == item.id
        }
    }

    private var displayPath: String {
        guard path.isEmpty else { return path }
        if item.path.isEmpty || ai.settings.paths[item.id] != nil { return "自动检测" }
        return "自动检测  ·  " + (item.path as NSString).abbreviatingWithTildeInPath
    }

    private var notes: String {
        if custom { return "仅使用受信任的程序。通过标准输入传入文字，模型与强度分别使用 --model 和 --reasoning-effort，留空则省略。" }
        if prioritizesSpeed {
            let hint = ai.catalog.fastCodex == nil ? "" : (ai.catalog.capableCodex == nil
                ? "高能力模型暂不可用，所有 Skill 使用日常模型。"
                : "可在编辑 Skill 时指定高能力模型。")
            return hint + "每次使用独立会话。预热可能联网，不发送正文。关闭后恢复手动设置。"
        }
        if item.id == "codex" { return "可从本地缓存选择模型或直接输入。留空沿用本机配置，运行时跳过项目规则和插件。" }
        return "留空沿用 CLI 设置。获取模型列表可能需要联网登录。"
    }

    private var modelSelection: some View {
        LabeledContent("模型") {
            TextField("模型标识", text: $model, prompt: Text(modelHint))
                .labelsHidden().multilineTextAlignment(.trailing).lineLimit(1)
            if !custom {
                Menu {
                    Button("使用 CLI 默认模型") { model = "" }
                    if !choices.isEmpty {
                        Divider()
                        ForEach(choices) { choice in
                            Button(choice.id) { model = choice.id }
                        }
                    }
                    if ["agy", "grok"].contains(item.id) {
                        Divider()
                        Button("从 CLI 获取模型…") {
                            loading = true
                            errorMessage = nil
                            Task {
                                defer { loading = false }
                                do { try await ai.requestModels(item) }
                                catch { errorMessage = "暂时无法获取模型。请检查登录状态，或手动输入模型标识。" }
                            }
                        }.disabled(item.path.isEmpty)
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down").frame(width: 18)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("选择模型").help("选择模型")
            }
        }
    }

    private func save() {
        // Fast mode is an override. Keep the saved manual choices even if the cache has changed.
        let savedModel = prioritizesSpeed ? (ai.settings.models[item.id] ?? "") : cleanModel
        let savedEffort = prioritizesSpeed ? (ai.settings.efforts?[item.id] ?? "") : effort
        guard AIPoint.validModel(savedModel) else {
            errorMessage = "请输入有效的模型标识，或留空。"
            return
        }
        guard prioritizesSpeed || savedEffort.isEmpty || levels.contains(savedEffort) else {
            errorMessage = "请为该模型选择可用的推理强度。"
            return
        }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await ai.setService(item.id, path: path, model: savedModel, effort: savedEffort,
                                        enabled: enabled, makeDefault: makeDefault, codexSpeedPreferred: speed)
                dismiss()
            } catch { errorMessage = error.localizedDescription }
        }
    }
}
