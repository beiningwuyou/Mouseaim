import MacMouseCore
import SwiftUI

struct PhraseSettingsView: View {
    @ObservedObject var library: PhraseLibrary
    @ObservedObject var ai: AIWorkspace
    @State private var query = ""
    @State private var category: String?
    @State private var editor: Phrase?
    @State private var removal: Phrase?
    @State private var renaming = false

    var body: some View {
        let rows = library.matching(query, category: category)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SettingsGlyph(pane: .phrases, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text("常用语").font(.headline)
                    Text("点图钉置顶，拖动左侧手柄排序。点名称可编辑正文和分类。")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("打开常用 Prompt", action: library.show).disabled(library.items.isEmpty)
            }.padding(.vertical, 6)
            toolbar
            if let issue = library.error {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            VStack(spacing: 0) {
                if !library.items.isEmpty {
                    search
                    Divider()
                    if !library.categories.isEmpty {
                        HStack {
                            PhraseCategories(library: library, selection: $category)
                            if let category, !category.isEmpty {
                                Button("管理分类…", systemImage: "folder.badge.gearshape") { renaming = true }
                                    .fixedSize().buttonStyle(.borderless)
                                    .disabled(library.readOnly)
                            }
                        }.padding(.horizontal, 10).frame(height: 43)
                        Divider()
                    }
                }
                if rows.isEmpty {
                    if library.items.isEmpty {
                        ContentUnavailableView("还没有常用语", systemImage: "text.quote",
                            description: Text("新建常用语，或从已有 Skill 添加提示词。"))
                    } else {
                        ContentUnavailableView("没有匹配的常用语", systemImage: "magnifyingglass")
                    }
                } else {
                    PhraseSettingsRows(library: library, rows: rows, category: category, query: query) {
                        editor = $0
                    } actions: { phrase in
                        Button("复制", systemImage: "doc.on.doc") { library.copy(phrase) }
                            .buttonStyle(PaletteButtonStyle()).labelStyle(.iconOnly)
                            .help("复制「\(phrase.title)」").foregroundStyle(.secondary)
                        Menu {
                            Button("编辑…", systemImage: "pencil") { editor = phrase }
                            Divider()
                            Button("删除…", systemImage: "trash", role: .destructive) { removal = phrase }
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.title3).frame(width: 24, height: 28)
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .accessibilityLabel("「\(phrase.title)」的更多操作").disabled(library.readOnly)
                    }.padding(.horizontal, 5)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.primary.opacity(0.018), in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.09), lineWidth: 0.75) }
            Text("常用语以明文保存在本机。复制或粘贴时会写入系统剪贴板。")
                .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: 716).padding(.horizontal, 24).padding(.vertical, 20)
        .frame(maxWidth: .infinity)
        .sheet(item: $editor) { phrase in
            PhraseEditor(library: library, phrase: phrase) { saved in
                if category != nil { category = saved.category }
                if !library.matching(query, category: category).contains(where: { $0.id == saved.id }) { query = "" }
            }
        }
        .sheet(isPresented: $renaming) {
            if let category {
                PhraseCategoryEditor(library: library, original: category, name: category) { self.category = $0 }
            }
        }
        .onChange(of: library.items) { _, items in
            if let category, !items.contains(where: { $0.category == category }) { self.category = nil }
        }
        .alert("删除「\(removal?.title ?? "")」？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { phrase in
            Button("删除", role: .destructive) { library.remove(phrase) }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("删除后无法恢复。原来的 Skill 和剪贴板内容会保留。") }
    }

    private var toolbar: some View {
        let templates = ai.settings.skills.filter { !$0.instruction.isEmpty }
        return HStack {
            Text("已保存 · \(library.items.count)").font(.headline)
            Spacer()
            if !templates.isEmpty {
                Menu("从 Skill 添加", systemImage: "wand.and.stars") {
                    ForEach(templates) { skill in
                        Button(skill.name) {
                            editor = Phrase(title: skill.name, text: skill.instruction, category: category ?? "")
                        }
                    }
                }.menuStyle(.borderlessButton).fixedSize().help("将提示词复制为独立草稿，不运行 Skill")
            }
            Button("新建常用语…", systemImage: "plus") {
                editor = Phrase(category: category ?? "")
            }
        }.disabled(library.readOnly)
    }

    private var search: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索名称、正文或分类", text: $query)
                .labelsHidden().textFieldStyle(.plain).autocorrectionDisabled()
            if !query.isEmpty {
                Button("清除搜索", systemImage: "xmark.circle.fill") { query = "" }
                    .buttonStyle(.plain).labelStyle(.iconOnly).foregroundStyle(.secondary)
            }
        }.padding(.horizontal, 14).frame(height: 38)
    }
}

private struct PhraseCategoryEditor: View {
    @ObservedObject var library: PhraseLibrary
    let original: String
    @State var name: String
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let issue = Phrase.categoryError(name)
        let merging = value != original && library.categories.contains(value)
        let count = library.items.filter { $0.category == original }.count
        VStack(alignment: .leading, spacing: 14) {
            Text("管理分类「\(original)」").font(.headline)
            TextField("分类名称", text: $name, prompt: Text("留空移至未分类")).autocorrectionDisabled()
            if let message = issue ?? library.error {
                Text(message).foregroundStyle(.red)
            } else if value.isEmpty {
                Text("移除分类，\(count) 条常用语会保留在「未分类」中。")
            } else if merging {
                Text("将 \(count) 条常用语合并到已有分类「\(value)」。")
            } else {
                Text("名称会同步更新到 \(count) 条常用语。清空名称可移除分类。").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button(value.isEmpty ? "移至未分类" : (merging ? "合并分类" : "保存")) {
                    if library.renameCategory(original, to: value) { onSave(value); dismiss() }
                }.buttonStyle(.borderedProminent).disabled(value == original || issue != nil || library.readOnly)
            }
        }.padding(20).frame(width: 410)
    }
}

struct PhraseEditor: View {
    @ObservedObject var library: PhraseLibrary
    @State var phrase: Phrase
    var onSave: ((Phrase) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let issue = library.validationError(for: phrase)
        VStack(alignment: .leading, spacing: 0) {
            Text(library.items.contains { $0.id == phrase.id } ? "编辑常用语" : "新建常用语")
                .font(.title2.weight(.semibold)).padding([.horizontal, .top], 20)
            Form {
                Section {
                    TextField("名称", text: $phrase.title, prompt: Text("例如，A 站开发 · 检查提交"))
                        .autocorrectionDisabled()
                    HStack {
                        TextField("分类", text: $phrase.category, prompt: Text("输入新分类，留空为未分类"))
                            .autocorrectionDisabled()
                        Menu("选择分类", systemImage: "folder") {
                            Button("未分类") { phrase.category = "" }
                            if !library.categories.isEmpty { Divider() }
                            ForEach(library.categories, id: \.self) { name in
                                Button(name) { phrase.category = name }
                            }
                        }.menuStyle(.borderlessButton).fixedSize()
                    }
                    Toggle("置顶", isOn: $phrase.isPinned)
                }
                Section {
                    TextEditor(text: $phrase.text).autocorrectionDisabled()
                        .font(.body).frame(height: 186).scrollContentBackground(.hidden)
                        .accessibilityLabel("正文")
                } header: {
                    Text("正文")
                } footer: {
                    Text("复制时保留原文和 {{input}} 等占位符。请勿保存密码或密钥。")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.formStyle(.grouped)
            HStack {
                if let issue, !phrase.title.isEmpty && !phrase.text.isEmpty {
                    Text(issue).foregroundStyle(.red)
                } else if let message = library.error {
                    Text(message).foregroundStyle(.red)
                }
                Spacer()
                Button("取消") { dismiss() }
                Button("保存") {
                    if library.save(phrase) {
                        if let saved = library.items.first(where: { $0.id == phrase.id }) { onSave?(saved) }
                        dismiss()
                    }
                }.buttonStyle(.borderedProminent).disabled(issue != nil || library.readOnly)
            }.padding([.horizontal, .bottom], 20)
        }.frame(width: 530, height: 532)
    }
}
