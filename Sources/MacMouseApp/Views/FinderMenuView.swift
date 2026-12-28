import MacMouseCore
import SwiftUI
import UniformTypeIdentifiers

struct FinderMenuView: View {
    @ObservedObject var appState: AppState

    @State private var showingAddAction = false
    @State private var editingEntry: FinderMenuEntry?
    @State private var showingReset = false
    @State private var isDropTargeted = false
    @State private var demoResultText: String?
    @State private var demoResultTitle = ""

    private var scene: FinderScene { appState.selectedScene }
    private var customActions: [String: CustomAction] { appState.config.customActions }
    private var entries: [FinderMenuEntry] { appState.config.menuEntries(for: scene) }
    // Availability only distinguishes single and multiple items and checks the first extension.
    private var fileExamples: [String] {
        appState.useRealFilesMode ? appState.realSelectedURLs.prefix(2).map(\.lastPathComponent) : appState.sampleFiles
    }
    private var realScene: FinderScene {
        FinderMenuAvailability.inferScene(urls: appState.realSelectedURLs)
    }
    private var hasTarget: Bool {
        guard appState.useRealFilesMode else { return true }
        return realScene == scene && (!appState.realSelectedURLs.isEmpty || appState.realTargetDirectory != nil)
    }
    private var availableIDs: [String] {
        let assigned = Set(entries.map(\.id))
        return FinderMenuAvailability.assignableFinderMenuActionIDs(customActions: customActions)
            .filter { !assigned.contains($0) && isAvailable($0) }
    }

    private func isAvailable(_ id: String) -> Bool {
        FinderMenuAvailability.isSupportedInFinderMenu(actionID: id, customActions: customActions)
            && (id != "addToBasket" || appState.config.preferences.fileBasketEnabled)
            && FinderMenuAvailability.isAvailable(actionID: id, in: scene, fileNames: hasTarget ? fileExamples : appState.sampleFiles)
    }

    var body: some View {
        GeometryReader { geo in
            page(compact: geo.size.width < 680)
        }
    }

    private func page(compact: Bool) -> some View {
        let columns = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 22))
                              : AnyLayout(HStackLayout(alignment: .top, spacing: 22))
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Picker("右键点按位置", selection: $appState.selectedScene) {
                        ForEach(FinderScene.allCases) { scene in
                            Text(scene.title).tag(scene)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 392)
                    Spacer(minLength: 0)
                    if compact { fileTools.labelStyle(.iconOnly) }
                    else { fileTools }
                }

                if !extensionReady {
                    extensionStatus
                    Divider()
                }
                columns {
                    editor.frame(maxWidth: .infinity)
                    preview.frame(maxWidth: .infinity)
                }
                if extensionReady {
                    Divider()
                    extensionStatus
                }
            }
            .padding(compact ? 16 : 24)
            .frame(maxWidth: 950)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $showingAddAction) {
            ActionPickerSheet(
                title: "添加到「\(scene.title)」",
                actionIDs: availableIDs,
                currentActionID: "",
                customActions: customActions,
                allowShortcutRecording: false,
                onSelect: add
            )
        }
        .sheet(item: $editingEntry) { item in
            MenuEntryEditSheet(entry: item, customActions: customActions) { updated in
                update(item) { $0 = updated }
            } onRemove: {
                remove(item)
            }
        }
        .alert(demoResultTitle, isPresented: Binding(
            get: { demoResultText != nil },
            set: { if !$0 { demoResultText = nil } }
        ), presenting: demoResultText) { text in
            Button("复制示例文本") {
                appState.copyToClipboard(text)
                appState.showToast("示例文本已复制")
            }
            Button("关闭", role: .cancel) {}
        } message: { text in
            Text(text)
        }
    }

    private var fileTools: some View {
        HStack(spacing: 8) {
            if appState.basketAvailable {
                Button("中转站", systemImage: "basket") { appState.performQuickTool("fileBasket") }
                    .help("打开中转站")
            } else {
                Button("中转站设置", systemImage: "basket") { appState.selectSection(.basket) }
                    .help("前往中转站设置")
            }
            Button("常用目录", systemImage: "folder") { appState.performQuickTool("favorites") }
                .help("浏览或收藏文件夹，撤销最近一次移动")
        }
        .fixedSize()
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("菜单项").font(.headline)
                Spacer()
                Menu {
                    ForEach(availableIDs, id: \.self) { id in
                        let action = ActionCatalog.descriptor(for: id, customActions: customActions)
                        Button(action.title, systemImage: action.symbolName) { add(id) }
                    }
                    Divider()
                    Button("浏览可用动作…", systemImage: "magnifyingglass") { showingAddAction = true }
                } label: {
                    Label("添加动作", systemImage: "plus")
                }
                .fixedSize()
                .disabled(availableIDs.isEmpty)
            }
            .frame(minHeight: 25)

            GroupBox {
                if entries.isEmpty {
                    ContentUnavailableView("尚未添加动作", systemImage: "menubar.rectangle",
                                           description: Text("点按「添加动作」来设置菜单。"))
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    List {
                        ForEach(entries) { item in
                            menuRow(item)
                                .listRowInsets(EdgeInsets(top: 5, leading: 4, bottom: 5, trailing: 4))
                        }
                        .onMove(perform: moveEntries)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .frame(height: CGFloat(min(6, entries.count)) * 52 + 12)
                    .id(scene)
                }
            }
            Button("恢复本组默认…") { showingReset = true }
                .controlSize(.small)
                .confirmationDialog("恢复「\(scene.title)」的默认菜单？", isPresented: $showingReset) {
                    Button("恢复默认", role: .destructive) { appState.resetCurrentSection() }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("将替换这组菜单项和显示顺序。动作库中的自定义动作会保留。")
                }
        }
    }

    private func menuRow(_ item: FinderMenuEntry) -> some View {
        let action = ActionCatalog.descriptor(for: item.id, customActions: customActions)
        let title = item.displayTitle(customActions: customActions)
        let available = isAvailable(item.id)
        let subtitle = item.level == .more ? item.level.title : (customActions[item.id] != nil ? "自定义" : nil)
        return HStack(spacing: 9) {
            Image(systemName: "line.3.horizontal")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .help("拖动调整菜单顺序")
                .accessibilityHidden(true)
            Image(systemName: action.symbolName)
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            Button {
                editingEntry = item
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).lineLimit(1).truncationMode(.middle)
                    if let hint = available ? subtitle : (item.id == "addToBasket" ? "中转站已停用" : "当前选择不可用") {
                        Text(hint).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("编辑「\(title)」的名称和显示位置")
            .accessibilityHint("点按编辑名称和显示位置")
            .accessibilityAction(named: "上移") { move(item, by: -1) }
            .accessibilityAction(named: "下移") { move(item, by: 1) }

            Toggle("显示「\(title)」", isOn: Binding(
                get: { item.enabled },
                set: { enabled in update(item) { $0.enabled = enabled } }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)

            Menu {
                editCommands(item)
            } label: {
                Label("编辑「\(title)」", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .contextMenu { editCommands(item) }
    }

    @ViewBuilder private func editCommands(_ item: FinderMenuEntry) -> some View {
        Button("编辑菜单项…", systemImage: "pencil") { editingEntry = item }
        Button(item.level == .more ? "移到主菜单" : "移到「更多操作」", systemImage: "menubar.rectangle") {
            update(item) { $0.level = item.level == .more ? .main : .more }
        }
        Divider()
        Button("上移", systemImage: "arrow.up") { move(item, by: -1) }.disabled(entries.first?.id == item.id)
        Button("下移", systemImage: "arrow.down") { move(item, by: 1) }.disabled(entries.last?.id == item.id)
        Divider()
        Button("从菜单移除", systemImage: "minus.circle", role: .destructive) { remove(item) }
    }

    private func save(_ items: [FinderMenuEntry]) {
        appState.config.menu[scene] = items
        appState.persistConfig()
    }

    private func add(_ id: String) {
        guard availableIDs.contains(id) else { return }
        save(entries + [FinderMenuEntry(id: id)])
    }

    private func update(_ item: FinderMenuEntry, change: (inout FinderMenuEntry) -> Void) {
        var list = entries
        guard let index = list.firstIndex(where: { $0.id == item.id }) else { return }
        change(&list[index])
        save(list)
    }

    private func remove(_ item: FinderMenuEntry) {
        save(entries.filter { $0.id != item.id })
    }

    private func move(_ item: FinderMenuEntry, by delta: Int) {
        guard let index = entries.firstIndex(where: { $0.id == item.id }),
              entries.indices.contains(index + delta) else { return }
        moveEntries(from: [index], to: delta > 0 ? index + 2 : index - 1)
    }

    private func moveEntries(from indices: IndexSet, to offset: Int) {
        var list = entries
        guard indices.allSatisfy(list.indices.contains), (0...list.count).contains(offset) else { return }
        list.move(fromOffsets: indices, toOffset: offset)
        save(list)
    }

    private var extensionReady: Bool {
        appState.canReconnectFinder && !appState.finderNeedsReconnect && !appState.reconnectingFinderSync
    }

    private var extensionStatus: some View {
        HStack(spacing: 10) {
            if appState.reconnectingFinderSync {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: extensionReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(extensionReady ? Color.green : Color.orange)
                    .font(.title3)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("访达扩展 · \(appState.finderExtensionSummary)")
                    .font(extensionReady ? .body : .headline)
                if !extensionReady {
                    Text(extensionHint).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if appState.canReconnectFinder {
                Button("重新连接", action: appState.reconnectFinderSync)
                    .disabled(appState.reconnectingFinderSync)
            }
            if appState.isFinderSyncEnabled && !appState.config.preferences.enabled {
                Button("前往通用设置") { appState.selectSection(.general) }
            } else if appState.finderSyncBundlePresent {
                Button("打开扩展设置", action: appState.openExtensionSystemSettings)
            }
        }
    }

    private var extensionHint: String {
        guard appState.finderSyncBundlePresent else { return "请从完整的 Mouseaim.app 打开访达扩展。" }
        if appState.isFinderSyncEnabled && !appState.config.preferences.enabled {
            return "已暂停增强。请在「通用」中重新开启，恢复访达自定义菜单。"
        }
        guard appState.isFinderSyncEnabled else { return "打开扩展设置，启用 Mouseaim。也可从访达「服务」菜单使用文件工具。" }
        if appState.reconnectingFinderSync { return "正在等待访达扩展回应。" }
        switch appState.finderSyncStatus {
        case .offline: return "点击「重新连接」。若仍无响应，请在扩展设置中关闭再打开 Mouseaim。"
        case .snapshotUnavailable: return "扩展暂时无法读取当前设置。重新连接后，在访达中再次右键点按。"
        case .ready, .serving: return ""
        }
    }

    // MARK: - Live menu preview

    private var preview: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(appState.useRealFilesMode ? "文件操作" : "菜单预览").font(.headline)
                Spacer()
                Picker("试用对象", selection: Binding(
                    get: { appState.useRealFilesMode },
                    set: { real in
                        appState.useRealFilesMode = real
                        if real && (!appState.realSelectedURLs.isEmpty || appState.realTargetDirectory != nil) {
                            appState.selectedScene = realScene
                        }
                    }
                )) {
                    Text("示例文件").tag(false)
                    Text("真实文件").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .frame(minHeight: 25)

            GroupBox {
                VStack(alignment: .leading, spacing: 5) {
                    previewNotice
                    if hasTarget {
                        previewContent
                    } else {
                        ContentUnavailableView {
                            Label("尚未选择\(targetKind)", systemImage: "doc.badge.plus")
                        } description: {
                            Text("拖入\(targetKind)，或从访达中选择。")
                        } actions: {
                            chooseFiles
                        }
                        .frame(maxWidth: .infinity, minHeight: 208)
                    }
                }
            }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 12).strokeBorder(.tint, lineWidth: 2)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted, perform: handleDrop)

            if hasTarget {
                HStack {
                    if appState.useRealFilesMode { chooseFiles }
                    Spacer(minLength: 4)
                    Button(primaryActionTitle) { runPreviewMenuAction(primaryActionID) }
                }
            }
            if appState.useRealFilesMode && appState.lastRealRenameTransaction != nil {
                Button("撤销上次真实改名", systemImage: "arrow.uturn.backward") { appState.undoLastRealRename() }
                    .controlSize(.small)
            } else if !appState.useRealFilesMode && appState.undoSampleFiles != nil {
                Button("撤销示例改名", systemImage: "arrow.uturn.backward") { appState.undoSampleRename() }
                    .controlSize(.small)
            }
        }
    }

    private var targetKind: String {
        switch scene {
        case .space, .folder: "文件夹"
        case .file: "文件"
        case .many: "多个项目"
        }
    }

    @ViewBuilder private var previewNotice: some View {
        Group {
            if isDropTargeted && !appState.useRealFilesMode {
                Label("松开后将切换到真实文件。", systemImage: "arrow.down.doc")
            } else if appState.useRealFilesMode {
                Label {
                    Text("操作将直接应用到磁盘上的项目。").fontWeight(.medium)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
            } else {
                Label("仅使用示例，不会修改磁盘文件。", systemImage: "doc.text")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 8)
        .padding(.top, 5)
    }

    private var chooseFiles: some View {
        Button(hasTarget ? "更换\(targetKind)…" : "选择\(targetKind)…") {
            switch scene {
            case .space:
                appState.openRealFilePicker(prompt: "选择要试用空白处菜单的文件夹",
                                            canChooseFiles: false, allowsMultipleSelection: false) { urls in
                    if let folder = urls.first {
                        appState.loadRealSelection(urls: [], targetDirectory: folder)
                    }
                }
            case .folder:
                appState.openRealFilePicker(prompt: "选择文件夹", canChooseFiles: false, allowsMultipleSelection: false)
            case .file:
                appState.openRealFilePicker(prompt: "选择文件", canChooseDirectories: false, allowsMultipleSelection: false)
            case .many:
                appState.openRealFilePicker(prompt: "选择多个文件或文件夹")
            }
        }
    }

    private var primaryActionID: String {
        switch scene {
        case .many: "rename"
        case .file: "path"
        case .folder, .space: "new"
        }
    }

    private var primaryActionTitle: String {
        switch scene {
        case .many: appState.useRealFilesMode ? "批量重命名…" : "试用改名…"
        case .file: appState.useRealFilesMode ? "复制完整路径" : "查看示例路径"
        case .folder, .space: appState.useRealFilesMode ? "新建文件…" : "试用新建…"
        }
    }

    private var selectionLabel: String {
        let files = fileExamples
        let count = appState.useRealFilesMode ? appState.realSelectedURLs.count : appState.sampleFiles.count
        switch scene {
        case .space: return "文件夹空白处"
        case .many: return "已选中 \(count) 个项目"
        case .folder: return appState.useRealFilesMode ? (files.first ?? "文件夹") : "项目素材"
        case .file: return files.first ?? "未命名"
        }
    }

    private var selectionIcon: String {
        switch scene {
        case .space, .folder: "folder.fill"
        case .many: "doc.on.doc.fill"
        case .file: "doc.fill"
        }
    }

    private var previewContent: some View {
        let visible = entries.filter { $0.enabled && isAvailable($0.id) }
        let main = visible.filter { $0.level == .main }
        let more = visible.filter { $0.level == .more }
        let folder = appState.useRealFilesMode ? appState.realTargetDirectory?.path : "项目素材"
        return VStack(spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: selectionIcon).foregroundStyle(.tint).font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(selectionLabel).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    if let folder, folder != selectionLabel {
                        Text(folder).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(folder)
                    }
                }
                Spacer()
                Menu {
                    previewCommands(main, more)
                } label: {
                    Label("打开右键菜单", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .fixedSize()
                .disabled(visible.isEmpty)
                .help("打开菜单，也可右键点按选中项")
            }
            .frame(minHeight: 38)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            if visible.isEmpty {
                Text("此处没有可用的菜单项。请先添加或启用动作。")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(main) { item in
                        PreviewAction(item: item, customActions: customActions) {
                            runPreviewMenuAction(item.id)
                        }
                    }
                    if !more.isEmpty {
                        Menu {
                            previewCommands(more, [])
                        } label: {
                            Label("更多操作", systemImage: "ellipsis.circle")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .menuStyle(.borderlessButton)
                        .padding(.horizontal, 9)
                        .frame(minHeight: 28)
                    }
                }
                .padding(5)
                .frame(maxWidth: 235)
                .controlSurface(in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .padding(.vertical, 6)
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, minHeight: 192, alignment: .top)
        .contentShape(Rectangle())
        .contextMenu { previewCommands(main, more) }
    }

    @ViewBuilder private func previewCommands(_ main: [FinderMenuEntry], _ more: [FinderMenuEntry]) -> some View {
        ForEach(main) { item in command(item) }
        if !more.isEmpty {
            Menu("更多操作") {
                ForEach(more) { item in command(item) }
            }
        }
    }

    private func command(_ item: FinderMenuEntry) -> some View {
        Button(item.displayTitle(customActions: customActions),
               systemImage: ActionCatalog.descriptor(for: item.id, customActions: customActions).symbolName) {
            runPreviewMenuAction(item.id)
        }
    }

    private func runPreviewMenuAction(_ actionID: String) {
        if appState.useRealFilesMode {
            guard hasTarget else { return }
            appState.executeRealFileAction(actionID)
            return
        }
        // Sample demo mode (non-destructive)
        let demoBase = "/Mouseaim-Demo/Desktop/项目素材/"
        let files = appState.selectedScene == .many
            ? appState.sampleFiles
            : (appState.selectedScene == .file ? Array(appState.sampleFiles.prefix(1)) : ["项目素材"])

        switch actionID {
        case "rename":
            appState.finderSheet = FinderSheet(content: .batchRename(realURLs: nil))
        case "new", "md", "text":
            let template: NewFileTemplate = actionID == "text" ? .plainText : .markdown
            appState.finderSheet = FinderSheet(content: .newFile(directory: nil, template: template))
        case "path":
            demoResultTitle = "复制完整路径（示例）"
            demoResultText = files.map { appState.selectedScene == .many || appState.selectedScene == .file ? demoBase + $0 : String(demoBase.dropLast()) }.joined(separator: "\n")
        case "filename":
            demoResultTitle = "复制文件名（示例）"
            demoResultText = files.joined(separator: "\n")
        case "stem":
            demoResultTitle = "复制不含扩展名的文件名（示例）"
            demoResultText = files.map { FinderFileOperations.stem(of: $0) }.joined(separator: "\n")
        case "content":
            demoResultTitle = "复制文件内容（示例）"
            demoResultText = "这是一份示例文稿。"
        default:
            let title = ActionCatalog.descriptor(for: actionID, customActions: appState.config.customActions).title
            appState.showToast("示例预览 · \(title)")
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let files = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !files.isEmpty else { return false }

        // Providers can finish in a different order. Preserve the selection order for numbering.
        let group = DispatchGroup()
        let collector = DroppedFiles()
        for (index, provider) in files.enumerated() {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                defer { group.leave() }
                if let data = item as? Data {
                    collector.add(URL(dataRepresentation: data, relativeTo: nil), at: index)
                } else {
                    collector.add(item as? URL, at: index)
                }
            }
        }
        group.notify(queue: .main) {
            let urls = collector.urls
            guard !urls.isEmpty else {
                appState.showToast("无法读取拖入的项目")
                return
            }
            if scene == .space, FinderMenuAvailability.inferScene(urls: urls) == .folder {
                appState.loadRealSelection(urls: [], targetDirectory: urls.first)
            } else {
                appState.loadRealSelection(urls: urls)
            }
            appState.showToast("已选择 \(urls.count) 个真实项目")
        }
        return true
    }
}

private final class DroppedFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int: URL] = [:]

    func add(_ url: URL?, at index: Int) {
        guard let url, url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return }
        lock.withLock { storage[index] = url.standardizedFileURL }
    }

    var urls: [URL] {
        lock.withLock {
            var seen = Set<URL>()
            return storage.keys.sorted().compactMap { storage[$0] }.filter { seen.insert($0).inserted }
        }
    }
}

private struct PreviewAction: View {
    let item: FinderMenuEntry
    let customActions: [String: CustomAction]
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        let desc = ActionCatalog.descriptor(for: item.id, customActions: customActions)
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: desc.symbolName).frame(width: 19)
                    .foregroundStyle(Color(nsColor: hovered ? .selectedMenuItemTextColor : .labelColor))
                Text(item.displayTitle(customActions: customActions)).lineLimit(1)
                    .foregroundStyle(Color(nsColor: hovered ? .selectedMenuItemTextColor : .labelColor))
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(hovered ? Color(nsColor: .selectedContentBackgroundColor) : .clear,
                    in: RoundedRectangle(cornerRadius: 10))
        .onHover { hovered = $0 }
        .help(item.displayTitle(customActions: customActions))
    }
}


private struct MenuEntryEditSheet: View {
    @Environment(\.dismiss) private var dismiss

    let entry: FinderMenuEntry
    let customActions: [String: CustomAction]
    let onSave: (FinderMenuEntry) -> Void
    let onRemove: () -> Void

    @State private var title: String
    @State private var level: MenuLevel

    init(entry: FinderMenuEntry, customActions: [String: CustomAction], onSave: @escaping (FinderMenuEntry) -> Void, onRemove: @escaping () -> Void) {
        self.entry = entry
        self.customActions = customActions
        self.onSave = onSave
        self.onRemove = onRemove
        _title = State(initialValue: entry.displayTitle(customActions: customActions))
        _level = State(initialValue: entry.level)
    }

    var body: some View {
        let defaultName = ActionCatalog.descriptor(for: entry.id, customActions: customActions).title
        VStack(alignment: .leading, spacing: 18) {
            Text("编辑菜单项").font(.title3.bold())
            Form {
                LabeledContent("动作", value: defaultName)
                TextField("显示名称", text: $title, prompt: Text(defaultName))
                Picker("显示位置", selection: $level) {
                    ForEach(MenuLevel.allCases) { level in
                        Text(level.title).tag(level)
                    }
                }
                .pickerStyle(.segmented)
            }
            .formStyle(.columns)
            HStack {
                Button("移除", role: .destructive) {
                    onRemove()
                    dismiss()
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("完成") {
                    var updated = entry
                    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.customTitle = (trimmed == defaultName) ? "" : trimmed
                    updated.level = level
                    onSave(updated)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 390)
    }
}
