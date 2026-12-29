import MacMouseCore
import SwiftUI

/// Samples are bundled text. Only a reviewed, saved draft becomes a quick action.
struct AIPromptGallery: View {
    static let size = CGSize(width: 672, height: 484)
    @ObservedObject var ai: AIWorkspace
    @Environment(\.dismiss) private var dismiss
    @State private var group: AIPromptTemplate.Group = .writing
    @State private var selection: String?
    @State private var editor: AISkill?

    init(ai: AIWorkspace, group: AIPromptTemplate.Group = .writing) {
        self.ai = ai
        _group = State(initialValue: group)
    }

    private var items: [AIPromptTemplate] { AIPromptTemplate.catalog.filter { $0.group == group } }
    private var current: AIPromptTemplate? {
        items.first { $0.id == selection } ?? items.first { $0.saved(in: ai.settings) == nil } ?? items.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("精选 Skill").font(.title2.weight(.semibold))
            Picker("使用场景", selection: $group) {
                ForEach(AIPromptTemplate.Group.allCases, id: \.self) { category in
                    Text(category.rawValue).tag(category)
                }
            }
            .pickerStyle(.segmented).labelsHidden()
            HStack(alignment: .top, spacing: 16) {
                List(selection: Binding(get: { current?.id }, set: { selection = $0 })) {
                    ForEach(items) { item in
                        HStack {
                            Label(item.name, systemImage: item.symbol)
                            Spacer()
                            if let stored = item.saved(in: ai.settings) {
                                let hidden = stored.showInQuickPanel == false
                                Image(systemName: hidden ? "eye.slash" : "checkmark")
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel(hidden ? "已保存，未勾选" : "已在快捷菜单")
                                    .help(hidden ? "已保存，未在快捷菜单显示" : "已在快捷菜单")
                            }
                        }.padding(.vertical, 6).tag(item.id)
                    }
                }
                .listStyle(.sidebar).scrollContentBackground(.hidden).frame(width: 182)
                .accessibilityLabel("可用模板")
                if let item = current {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 15) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(item.name).font(.title3.weight(.semibold))
                                Text(item.useCase).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            sample("选中文字", item.input)
                            Divider()
                            sample("结果示例", item.output)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
                    }
                    .background(.background, in: RoundedRectangle(cornerRadius: 10))
                    .overlay { RoundedRectangle(cornerRadius: 10).stroke(.separator, lineWidth: 0.5) }
                    .id(item.id)
                }
            }
            Divider()
            HStack {
                let saved = current?.saved(in: ai.settings)
                Text(saved == nil ? "保存后加入快捷菜单。默认先确认发送，再预览结果。" : "已有同名 Skill。右侧为内置示例，已保存的内容保持不变。")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 16)
                Button("关闭") { dismiss() }
                Button(saved == nil ? "编辑并添加…" : "查看已保存项…") {
                    selection = current?.id
                    editor = saved ?? current?.draft()
                }
                .buttonStyle(.borderedProminent)
                .disabled(current == nil)
            }
        }
        .padding(20)
        .frame(width: Self.size.width, height: Self.size.height)
        .sheet(item: $editor) { skill in AISkillEditor(ai: ai, skill: skill) }
    }

    private func sample(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
            Text(text).lineSpacing(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
}
