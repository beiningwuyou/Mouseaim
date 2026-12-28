import AppKit
import Foundation
import MacMouseCore

struct FinderSheet: Identifiable {
    enum Content: Equatable {
        case newFile(directory: URL?, template: NewFileTemplate)
        case createFolder(directory: URL)
        case batchRename(realURLs: [URL]?)
        case customAction(CustomActionConfirmContext)
        case openWith(files: [URL])
        case copyContent(fileURL: URL)
    }

    let id = UUID()
    let content: Content
}

extension AppState {
    func wireFinderActions() {
        eventTapController.onFinderActionRequested = { [weak self] actionID, origin in
            self?.handleFinderActionFromGlobalInput(actionID, origin: origin)
        }
        servicesProvider.onCopyText = { [weak self] _, message in
            if !message.isEmpty {
                self?.showToast(message)
            }
        }
        servicesProvider.onValidationRejected = { [weak self] message in
            self?.showToast(message)
        }
        servicesProvider.onOpenNewFileForDirectory = { [weak self] dir, template in
            self?.presentRealNewFileSheet(directory: dir, template: template)
        }
        servicesProvider.onOpenCreateFolderForDirectory = { [weak self] dir in
            self?.presentRealCreateFolderSheet(directory: dir)
        }
        servicesProvider.onOpenBatchRenameForFiles = { [weak self] urls in
            self?.presentRealBatchRenameSheet(urls: urls)
        }
        servicesProvider.onOpenWithAppChooser = { [weak self] urls in
            self?.presentOpenWithAppChooser(urls: urls)
        }
        servicesProvider.onRequestCopyContentConfirm = { [weak self] fileURL in
            self?.presentCopyContentConfirmSheet(fileURL: fileURL)
        }
        servicesProvider.onRequestCustomMenuActionConfirm = { [weak self] actionID, sceneRaw, targetDir, files in
            self?.presentCustomMenuActionConfirm(actionID: actionID, sceneRaw: sceneRaw, targetDir: targetDir, files: files)
        }
        servicesProvider.onFileAction = { [weak self] action, handoff in
            guard let self else { return }
            // A named pasteboard is not proof of origin. Honor the local
            // switches even if Finder is still showing an old menu snapshot.
            guard self.config.preferences.enabled,
                  let scene = FinderScene(rawValue: handoff.scene),
                  self.config.customActions[action.rawValue] == nil,
                  self.isFinderMenuItemEnabled(action.rawValue, in: scene)
            else {
                self.notice.show("该访达菜单项已停用，请检查「访达右键菜单」设置。")
                return
            }
            self.performFileAction(action, urls: handoff.selectedFileURLs, directory: handoff.targetDirectoryURL,
                                   format: handoff.clipboardFormat)
        }
    }

    private func isFinderMenuItemEnabled(_ id: String, in scene: FinderScene) -> Bool {
        config.menuEntries(for: scene).contains { $0.id == id && $0.enabled }
    }

    public func loadRealSelection(urls: [URL], targetDirectory: URL? = nil) {
        let fm = FileManager.default
        let cleanURLs = urls
            .map(\.standardizedFileURL)
            .filter { $0.isFileURL && fm.fileExists(atPath: $0.path) }
        useRealFilesMode = true
        if let targetDirectory, fm.fileExists(atPath: targetDirectory.path) {
            realTargetDirectory = targetDirectory.standardizedFileURL
        } else if let first = cleanURLs.first {
            realTargetDirectory = FinderSelection.existingDirectory(for: first) ?? first.deletingLastPathComponent()
        }
        realSelectedURLs = cleanURLs
        selectedScene = FinderMenuAvailability.inferScene(urls: cleanURLs)
    }

    public func openRealFilePicker(
        prompt: String = "选择真实文件或文件夹",
        canChooseFiles: Bool = true,
        canChooseDirectories: Bool = true,
        allowsMultipleSelection: Bool = true,
        onPicked: (([URL]) -> Void)? = nil
    ) {
        let panel = NSOpenPanel()
        panel.title = prompt
        panel.message = prompt
        panel.canChooseFiles = canChooseFiles
        panel.canChooseDirectories = canChooseDirectories
        panel.allowsMultipleSelection = allowsMultipleSelection
        // File tools should operate on the selected alias itself. Only resolve
        // aliases when the user is choosing a destination directory.
        panel.resolvesAliases = !canChooseFiles
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            loadRealSelection(urls: panel.urls)
            if let onPicked {
                onPicked(panel.urls)
            } else {
                showToast("已载入 \(panel.urls.count) 个真实项目")
            }
        }
    }

    // SwiftUI needs the window attached before presenting a sheet on a cold Finder launch.
    private func presentSheetAfterWindowReady(_ content: @escaping @MainActor (AppState) -> FinderSheet.Content) {
        onRequireMainWindowForSheet?()
        finderSheet = nil
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.finderSheet = FinderSheet(content: content(self))
        }
    }

    private func presentFinderSheet(_ content: FinderSheet.Content, files: [URL] = [],
                                    directory: URL?, scene: FinderScene? = nil) {
        loadRealSelection(urls: files, targetDirectory: directory)
        if let scene { selectedScene = scene }
        selectedSection = .menu
        presentSheetAfterWindowReady { _ in content }
    }

    public func presentRealNewFileSheet(directory: URL, template: NewFileTemplate) {
        presentFinderSheet(.newFile(directory: directory, template: template), directory: directory, scene: .space)
    }

    public func presentRealCreateFolderSheet(directory: URL) {
        presentFinderSheet(.createFolder(directory: directory), directory: directory, scene: .space)
    }

    private func existingFinderItems(_ urls: [URL], emptyMessage: String) -> [URL]? {
        let existing = urls.map(\.standardizedFileURL).filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            showToast(emptyMessage)
            return nil
        }
        return existing
    }

    public func presentRealBatchRenameSheet(urls: [URL]) {
        guard let files = existingFinderItems(urls, emptyMessage: "所选文件已不存在，无法重命名") else { return }
        presentFinderSheet(.batchRename(realURLs: files), files: files,
                           directory: files.first?.deletingLastPathComponent(), scene: files.count > 1 ? .many : .file)
    }

    public func presentOpenWithAppChooser(urls: [URL]) {
        guard let files = existingFinderItems(urls, emptyMessage: "所选文件已不存在") else { return }
        presentFinderSheet(.openWith(files: files), files: files, directory: files.first?.deletingLastPathComponent())
    }

    public func presentCopyContentConfirmSheet(fileURL: URL) {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            showToast("目标文件已不存在")
            return
        }
        presentFinderSheet(.copyContent(fileURL: fileURL), files: [fileURL], directory: fileURL.deletingLastPathComponent())
    }

    /// External requests identify a locally enabled action and always require confirmation.
    public func presentCustomMenuActionConfirm(actionID: String, sceneRaw: String, targetDir: URL?, files: [URL]) {
        guard let scene = FinderScene(rawValue: sceneRaw) else {
            showToast("无法识别的访达场景：\(sceneRaw)")
            return
        }
        guard let custom = config.customActions[actionID] else {
            showToast("本地配置中不存在该自定义动作，已拒绝执行。")
            return
        }
        guard isFinderMenuItemEnabled(actionID, in: scene) else {
            showToast("动作「\(custom.name)」未在「\(scene.title)」场景中启用，已拒绝执行。")
            return
        }
        let context = CustomActionConfirmContext(action: custom, scene: scene, targetDirectory: targetDir, selectedFiles: files)
        presentFinderSheet(.customAction(context), files: files, directory: targetDir, scene: scene)
    }

    /// Sends confirmed shortcuts only after Finder has taken focus.
    public func executeConfirmedFinderCustomAction(_ context: CustomActionConfirmContext) {
        let action = context.action
        switch action.type {
        case .shortcut:
            guard let stroke = ShortcutParser.parse(action.target) else {
                showToast("快捷键格式无效：\(action.target)")
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let finderApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
                finderApp?.activate()
                for _ in 0..<12 {
                    if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" {
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else {
                    self.showToast("未能切回「访达」前台，已取消发送快捷键以避免误发。")
                    return
                }
                SystemActionExecutor.postKeyStroke(stroke)
            }

        case .openApp:
            let trimmed = action.target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let workspace = NSWorkspace.shared
            let appURL: URL? = workspace.urlForApplication(withBundleIdentifier: trimmed)
                ?? {
                    let candidate = URL(fileURLWithPath: "/Applications/\(trimmed).app")
                    return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
                }()
            guard let appURL else {
                showToast("未找到应用「\(trimmed)」")
                return
            }
            let targets = !context.selectedFiles.isEmpty ? context.selectedFiles : (context.targetDirectory.map { [$0] } ?? [])
            if !targets.isEmpty {
                workspace.open(targets, withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
            } else {
                workspace.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
            }

        case .appleShortcut:
            let name = action.target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["run", name]
            try? process.run()

        case .openURL:
            if let url = URL(string: action.target.trimmingCharacters(in: .whitespacesAndNewlines)),
               let scheme = url.scheme?.lowercased(),
               ["http", "https"].contains(scheme) {
                NSWorkspace.shared.open(url)
            } else {
                showToast("仅支持打开 http/https 网址。")
            }
        }
    }

    private func performFileAction(_ action: FinderFileAction, urls: [URL], directory: URL?,
                                   format: FinderClipboardFormat? = nil) {
        if action == .addToBasket && !basketAvailable {
            notice.show("请先恢复增强并启用「中转站」。")
            return
        }
        if action.needsSelection && urls.isEmpty {
            pickFinderTarget(for: action.rawValue, kind: .items, prompt: "选择文件或文件夹", source: .live)
            return
        }
        switch action {
        case .favorites, .clipboard:
            performQuickTool(action.rawValue)
        case .addToBasket:
            fileBasket.add(urls)
        case .moveTo, .copyTo:
            destinations.show(sources: urls, mode: action == .moveTo ? .move : .copy)
        case .saveClipboard:
            guard let directory else {
                pickFinderTarget(for: action.rawValue, kind: .directory, prompt: "选择剪贴板内容的保存位置", source: .live)
                return
            }
            clipboardExport.show(directory: directory, format: format?.rawValue)
        }
    }

    private func handleFinderActionFromGlobalInput(_ actionID: String, origin: QuickActionOrigin?) {
        if ActionCatalog.quickToolIDs.contains(actionID) || BrowserTool(id: actionID) != nil
            || actionID == "fileBasket" || actionID == "favorites" {
            performQuickTool(actionID, origin: origin)
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let live = await LiveFinderSelectionResolver.queryLiveFinderContextAsync()
            performFinderAction(actionID, selection: live)
        }
    }

    public func executeRealFileAction(_ actionID: String, overrideURLs: [URL]? = nil) {
        let selection = FinderSelection(loadedFiles: realSelectedURLs, targetDirectory: realTargetDirectory,
                                        overrideURLs: overrideURLs)
        if let custom = config.customActions[actionID] {
            presentSheetAfterWindowReady { state in
                .customAction(.init(action: custom, scene: state.selectedScene,
                                    targetDirectory: selection.directory, selectedFiles: selection.files))
            }
            return
        }
        performFinderAction(actionID, selection: selection)
    }

    private func performFinderAction(_ actionID: String, selection: FinderSelection) {
        let files = selection.files
        if let action = FinderFileAction(rawValue: actionID) {
            performFileAction(action, urls: files, directory: selection.directory)
            return
        }

        let live = selection.source == .live
        func copy(_ items: [URL], as format: ([URL]) -> String, prompt: String, message: String) {
            guard !items.isEmpty else {
                return pickFinderTarget(for: actionID, kind: .items, prompt: prompt, source: selection.source)
            }
            copyToClipboard(format(items))
            showToast(message)
        }

        func withDirectory(_ prompt: String, _ run: @escaping (AppState, URL) -> Void) {
            if let directory = selection.workingDirectory { return run(self, directory) }
            pickFinderTarget(for: actionID, kind: .directory, prompt: prompt, source: selection.source) { state, picked in
                if let first = picked.first { run(state, first) }
            }
        }

        func withFiles(_ kind: FinderPicker, _ prompt: String, _ run: @escaping (AppState, [URL]) -> Void) {
            if !files.isEmpty { return run(self, files) }
            pickFinderTarget(for: actionID, kind: kind, prompt: prompt, source: selection.source, inSettings: run)
        }

        let copied = live ? "已复制当前访达" : "已复制"
        switch actionID {
        case "path":
            let targets = selection.pathTargets
            copy(targets, as: FinderFileOperations.formatPaths,
                 prompt: live ? "无法读取当前访达选区，请选择要复制路径的文件或文件夹" : "请选择要复制路径的文件或文件夹",
                 message: "\(copied) \(targets.count) 条完整路径")
        case "filename":
            copy(files, as: FinderFileOperations.formatFileNames,
                 prompt: live ? "无法读取当前访达选区，请选择要复制文件名的项目" : "请选择要复制文件名的项目",
                 message: "\(copied) \(files.count) 个文件名")
        case "stem":
            copy(files, as: FinderFileOperations.formatStems,
                 prompt: live ? "无法读取当前访达选区，请选择文件" : "请选择要复制主文件名的文件",
                 message: "\(copied)不含扩展名的文件名")
        case "content":
            guard let first = files.first else {
                let prompt = live ? "无法读取当前访达选区，请选择要复制内容的文本文件" : "请选择一个文本文件"
                return pickFinderTarget(for: actionID, kind: .textFile, prompt: prompt, source: selection.source)
            }
            do {
                copyToClipboard(try FinderFileOperations.readTextContent(of: first))
                showToast(live ? "已复制「\(first.lastPathComponent)」文本内容" : "已复制「\(first.lastPathComponent)」的文本内容")
            } catch {
                showToast(error.localizedDescription)
            }
        case "new", "md", "text":
            withDirectory(live ? "请选择新建文件的目标文件夹" : "请选择新建文件的目标目录") { state, directory in
                state.presentRealNewFileSheet(directory: directory, template: actionID == "text" ? .plainText : .markdown)
            }
        case "createFolder":
            withDirectory("请选择新建文件夹的目标目录") { $0.presentRealCreateFolderSheet(directory: $1) }
        case "rename":
            withFiles(.files, live ? "无法读取当前访达多选文件，请选择要批量重命名的真实文件" : "请选择要批量重命名的真实文件") {
                $0.presentRealBatchRenameSheet(urls: $1)
            }
        case "terminal":
            withDirectory(live ? "请选择要在终端中打开的文件夹" : "请选择要在终端中打开的目录") { _, directory in
                MacMouseServicesProvider.openInTerminal(directory: directory)
            }
        case "app":
            withFiles(.items, "请选择要用其他应用打开的文件") { $0.presentOpenWithAppChooser(urls: $1) }
        default:
            guard !live else { return }
            if ActionCatalog.quickToolIDs.contains(actionID) || actionID == "fileBasket" {
                performQuickTool(actionID)
            } else {
                SystemActionExecutor.execute(actionID: actionID, config: config)
            }
        }
    }

    private enum FinderPicker { case items, files, directory, textFile }

    private func pickFinderTarget(for actionID: String, kind: FinderPicker, prompt: String,
                                  source: FinderSelection.Source, inSettings: ((AppState, [URL]) -> Void)? = nil) {
        if source == .live {
            onRequireMainWindowForSheet?()
            selectedSection = .menu
            useRealFilesMode = true
        }
        openRealFilePicker(
            prompt: prompt,
            canChooseFiles: kind != .directory,
            canChooseDirectories: kind == .directory || kind == .items,
            allowsMultipleSelection: kind == .files || kind == .items
        ) { [weak self] picked in
            guard let self, !picked.isEmpty else { return }
            if source == .settings, let inSettings {
                inSettings(self, picked)
            } else {
                self.executeRealFileAction(actionID, overrideURLs: picked)
            }
        }
    }

    public func undoLastRealRename() {
        guard let tx = lastRealRenameTransaction else { return }
        do {
            try BatchRenameEngine.undo(transaction: tx)
            realSelectedURLs = tx.pairs.map { URL(fileURLWithPath: $0.originalPath) }
            lastRealRenameTransaction = nil
            showToast("已撤销上次批量重命名（\(tx.pairs.count) 个文件）")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    public func undoSampleRename() {
        guard let previous = undoSampleFiles else { return }
        sampleFiles = previous
        undoSampleFiles = nil
        showToast("已撤销示例文件重命名")
    }

    public func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
