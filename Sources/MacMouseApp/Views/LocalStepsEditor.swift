import MacMouseCore
import SwiftUI

/// The trial is isolated from the user's active selection, clipboard and saved recipe.
struct LocalStepsEditor: View {
    @Binding var skill: AISkill
    @State private var sample: String
    @State private var output = ""
    @State private var error: String?

    init(skill: Binding<AISkill>) {
        _skill = skill
        _sample = State(initialValue: Self.example(for: skill.wrappedValue.operations ?? []))
    }

    private var steps: [TextOperation] { skill.operations ?? [] }

    private static func example(for steps: [TextOperation]) -> String {
        if steps.contains(.formatJSON) || steps.contains(.minifyJSON) { return #"{"title":"发布检查","done":false}"# }
        if steps.contains(.extractLinks) { return "文档 https://example.com/docs\n首页 https://example.com\nhttps://example.com/docs" }
        if steps.contains(.extractEmails) { return "产品组 design@example.com\n测试组 qa@example.com" }
        if steps.contains(.joinLines) { return "今天完成了\n搜索栏的设计，\n明天开始试用。" }
        return "  核对需求\n测试 API\n\n核对需求\n更新文档  "
    }

    var body: some View {
        Section {
            ForEach(steps.indices, id: \.self) { index in
                HStack(spacing: 10) {
                    Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 18)
                    Picker("第 \(index + 1) 步", selection: binding(at: index)) {
                        ForEach(TextOperation.allCases) { item in Text(item.title).tag(item) }
                    }.labelsHidden()
                    Spacer(minLength: 12)
                    moveButton(index, by: -1)
                    moveButton(index, by: 1)
                    Button("删除第 \(index + 1) 步", systemImage: "minus.circle") {
                        guard steps.indices.contains(index) else { return }
                        skill.operations?.remove(at: index)
                    }.labelStyle(.iconOnly).buttonStyle(.borderless).disabled(steps.count == 1).help("删除步骤")
                }
            }
        } header: {
            HStack {
                Text("按顺序处理 · \(steps.count)/\(TextOperation.stepRange.upperBound)")
                Spacer()
                Menu("添加步骤", systemImage: "plus") {
                    ForEach(TextOperation.allCases) { item in
                        Button(item.title) { skill.operations?.append(item) }
                    }
                }.menuStyle(.borderlessButton).fixedSize().disabled(steps.count >= TextOperation.stepRange.upperBound)
            }
        }
        Section {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("试用文字").foregroundStyle(.secondary)
                    TextEditor(text: $sample).scrollContentBackground(.hidden).autocorrectionDisabled()
                        .font(.body).accessibilityLabel("试用文字").padding(.leading, -5)
                }
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text("处理结果").foregroundStyle(.secondary)
                    ScrollView {
                        Text(verbatim: error ?? output)
                            .foregroundStyle(error == nil ? .primary : .secondary)
                            .frame(maxWidth: .infinity, alignment: .topLeading).textSelection(.enabled)
                    }
                }
            }
            .frame(height: 102)
            .privacySensitive()
            .task(id: Trial(text: sample, steps: steps)) { await preview() }
        } header: {
            HStack {
                Text("即时试用")
                Text("仅本机预览，不保存或复制").font(.callout).fontWeight(.regular).foregroundStyle(.secondary)
                Spacer()
                Button("填入示例") { sample = Self.example(for: steps) }.buttonStyle(.borderless)
            }

        }
    }

    private func binding(at index: Int) -> Binding<TextOperation> {
        Binding(get: { steps.indices.contains(index) ? steps[index] : .trimLines }, set: { value in
            guard steps.indices.contains(index) else { return }
            skill.operations?[index] = value
        })
    }

    private func moveButton(_ index: Int, by offset: Int) -> some View {
        let up = offset < 0
        let target = index + offset
        return Button(up ? "上移" : "下移", systemImage: up ? "chevron.up" : "chevron.down") {
            guard steps.indices.contains(index), steps.indices.contains(target) else { return }
            skill.operations?.swapAt(index, target)
        }.buttonStyle(.borderless).labelStyle(.iconOnly).disabled(!steps.indices.contains(target))
            .help(up ? "上移" : "下移")
    }

    private struct Trial: Equatable {
        let text: String
        let steps: [TextOperation]
    }

    private func preview() async {
        do {
            try await Task.sleep(for: .milliseconds(100))
            let value = try await TextOperation.process(steps, text: sample)
            guard !Task.isCancelled else { return }
            output = value
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            output = ""
            self.error = error.localizedDescription
        }
    }
}
