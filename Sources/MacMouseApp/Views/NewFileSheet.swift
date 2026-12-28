import MacMouseCore
import SwiftUI

struct NewFileSheet: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var appState: AppState
    let directory: URL?

    @State private var selectedTemplate: NewFileTemplate
    @State private var fileName: String
    @State private var autoUniqueIfExists: Bool = false
    @State private var errorMessage: String = ""

    init(appState: AppState, directory: URL?, template: NewFileTemplate) {
        self.appState = appState
        self.directory = directory
        _selectedTemplate = State(initialValue: template)
        _fileName = State(initialValue: "未命名.\(template.fileExtension)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(directory != nil ? "新建文件" : "新建示例文件").font(.title3.bold())
            Form {
                TextField("文件名", text: $fileName)
                    .onChange(of: fileName) { errorMessage = "" }
                Picker("格式", selection: $selectedTemplate) {
                    ForEach(NewFileTemplate.allCases) { template in
                        Text(template.title).tag(template)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: selectedTemplate) {
                    let stem = FinderFileOperations.stem(of: fileName)
                    fileName = "\(stem.isEmpty ? "未命名" : stem).\(selectedTemplate.fileExtension)"
                }
                if let directory {
                    DestinationRow(directory: directory)
                    Toggle("同名时自动追加序号", isOn: $autoUniqueIfExists)
                        .onChange(of: autoUniqueIfExists) { errorMessage = "" }
                } else {
                    LabeledContent("位置") {
                        Text("项目素材（示例，不写入磁盘）").foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.columns)

            if !errorMessage.isEmpty {
                Text(errorMessage).foregroundStyle(.red).font(.callout)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(directory != nil ? "创建" : "模拟创建", action: performCreate)
                    .keyboardShortcut(.defaultAction)
                    .disabled(fileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 456)
    }

    private func performCreate() {
        if let directory {
            do {
                let created = try FinderFileOperations.createNewFile(
                    in: directory,
                    fileName: fileName,
                    template: selectedTemplate,
                    autoUniqueIfExists: autoUniqueIfExists
                )
                appState.loadRealSelection(urls: [created], targetDirectory: directory)
                appState.showToast("已创建 \(created.lastPathComponent)")
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        } else {
            do {
                let valid = try FinderFileOperations.validateNewFileName(fileName)
                let dup = appState.sampleFiles.contains {
                    $0.precomposedStringWithCanonicalMapping.lowercased() == valid.precomposedStringWithCanonicalMapping.lowercased()
                }
                if dup {
                    errorMessage = "示例目录已存在同名文件，请修改名称。"
                    return
                }
                appState.sampleFiles.insert(valid, at: 0)
                appState.undoSampleFiles = nil
                appState.selectedScene = .file
                appState.showToast("已在示例目录创建 \(valid)")
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

struct CreateFolderSheet: View {
    @Environment(\.dismiss) private var dismiss

    @ObservedObject var appState: AppState
    let directory: URL

    @State private var folderName = "新建文件夹"
    @State private var errorMessage = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("新建文件夹").font(.title3.bold())
            Form {
                TextField("文件夹名称", text: $folderName)
                    .onChange(of: folderName) { errorMessage = "" }
                DestinationRow(directory: directory)
            }
            .formStyle(.columns)

            if !errorMessage.isEmpty {
                Text(errorMessage).foregroundStyle(.red).font(.callout)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("创建") {
                    do {
                        let created = try FinderFileOperations.createNewFolder(in: directory, folderName: folderName)
                        appState.loadRealSelection(urls: [created], targetDirectory: created)
                        appState.showToast("已创建文件夹 \(created.lastPathComponent)")
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 420)
    }
}

private struct DestinationRow: View {
    let directory: URL

    var body: some View {
        LabeledContent("位置") {
            Label(directory.path, systemImage: "folder")
                .lineLimit(2)
                .truncationMode(.middle)
                .foregroundStyle(.secondary)
                .help(directory.path)
        }
    }
}
