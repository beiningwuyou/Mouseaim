import MacMouseCore
import SwiftUI

struct BatchRenameSheet: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var appState: AppState
    let realURLs: [URL]?

    @State private var ruleKind: RenameRuleKind
    @State private var baseText: String
    @State private var startNumber: String
    @State private var digits: Int
    @State private var replaceWith: String
    @State private var executionError: String = ""

    init(appState: AppState, realURLs: [URL]?) {
        self.appState = appState
        self.realURLs = realURLs
        let preset = appState.config.renamePreset
        _ruleKind = State(initialValue: preset.ruleType)
        _baseText = State(initialValue: preset.base)
        _startNumber = State(initialValue: String(preset.start))
        _digits = State(initialValue: preset.digits)
        _replaceWith = State(initialValue: preset.replaceWith)
    }

    private var targetURLs: [URL] {
        if let realURLs { return realURLs }
        let demoRoot = URL(fileURLWithPath: "/Mouseaim-Demo/Desktop/项目素材", isDirectory: true)
        return appState.sampleFiles.map { demoRoot.appendingPathComponent($0) }
    }

    private var parsedRule: RenameRule {
        RenameRule(
            kind: ruleKind,
            base: baseText,
            start: Int(startNumber) ?? -1,
            digits: digits,
            replaceWith: replaceWith
        )
    }

    private var preview: RenamePreviewResult {
        BatchRenameEngine.preview(
            urls: targetURLs,
            rule: parsedRule,
            checkDiskConflicts: realURLs != nil
        )
    }

    var body: some View {
        let result = preview
        let isRealMode = realURLs != nil
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text(isRealMode ? "批量重命名" : "批量重命名示例").font(.title3.bold())
                Text(isRealMode
                     ? "将更改磁盘上 \(targetURLs.count) 个项目的名称。原扩展名会保留。"
                     : "使用 \(targetURLs.count) 个示例文件预览，不会修改磁盘文件。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Picker("规则", selection: $ruleKind) {
                ForEach(RenameRuleKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 12) {
                Text(ruleKind.baseFieldLabel)
                TextField(ruleKind.baseFieldLabel, text: $baseText)
                if ruleKind == .sequence {
                    Text("起始编号")
                    TextField("1", text: $startNumber)
                        .monospacedDigit()
                        .frame(width: 68)
                    Picker("位数", selection: $digits) {
                        ForEach(1...5, id: \.self) { digit in
                            Text("\(digit)").tag(digit)
                        }
                    }
                    .fixedSize()
                } else if ruleKind == .replace {
                    Text("替换为")
                    TextField("替换为", text: $replaceWith)
                }
            }
            .textFieldStyle(.roundedBorder)

            Table(result.entries) {
                TableColumn("原文件名") { entry in
                    Text(entry.originalName).lineLimit(1).truncationMode(.middle)
                        .help(entry.sourceURL.path)
                }
                TableColumn("新文件名") { entry in
                    Text(entry.newName).lineLimit(1).truncationMode(.middle)
                        .fontWeight(entry.originalName == entry.newName ? .regular : .medium)
                        .help(entry.destinationURL.path)
                }
            }
            .tableStyle(.inset(alternatesRowBackgrounds: true))
            .frame(height: 184)

            if let error = result.validationError?.localizedDescription ?? (executionError.isEmpty ? nil : executionError) {
                Text(error).font(.callout).foregroundStyle(.red)
                    .lineLimit(3)
                    .help(error)
            }

            HStack {
                Button("保存预设") {
                    appState.config.renamePreset = RenamePreset(
                        ruleType: ruleKind,
                        base: baseText,
                        start: max(0, Int(startNumber) ?? 1),
                        digits: digits,
                        replaceWith: replaceWith
                    )
                    appState.persistConfig(toast: "下次打开时将使用此预设")
                }
                .disabled(ruleKind == .sequence && !(0...999_999).contains(Int(startNumber) ?? -1))

                Spacer()

                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isRealMode ? "确认重命名" : "模拟重命名", action: confirmRename)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!result.isValid)
            }
        }
        .padding(22)
        .frame(width: 556)
        .onChange(of: parsedRule) { executionError = "" }
    }

    private func confirmRename() {
        executionError = ""
        if let realURLs {
            do {
                let tx = try BatchRenameEngine.execute(urls: realURLs, rule: parsedRule)
                appState.lastRealRenameTransaction = tx
                appState.realSelectedURLs = tx.pairs.map { URL(fileURLWithPath: $0.renamedPath) }
                appState.showToast("已重命名 \(tx.pairs.count) 个文件，可撤销本次操作")
                dismiss()
            } catch {
                executionError = error.localizedDescription
            }
        } else {
            appState.undoSampleFiles = appState.sampleFiles
            appState.sampleFiles = preview.entries.map(\.newName)
            appState.selectedScene = .many
            appState.showToast("已重命名 \(appState.sampleFiles.count) 个示例文件，可在右键菜单页撤销")
            dismiss()
        }
    }
}
