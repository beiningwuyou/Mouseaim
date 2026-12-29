import AppKit
import MacMouseCore
import XCTest
@testable import MacMouseApp

/// Exercise the AppKit side without installing the extension, touching the
/// system clipboard, activating Finder, or listening to real mouse events.
final class FileToolsIntegrationTests: XCTestCase {
    @MainActor
    private func waitForPresentation() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @MainActor
    private func withFinderState(_ check: @MainActor (AppState, URL) async throws -> Void) async throws {
        let suite = "local.macmouse.finder-tests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let state = AppState(configStore: ConfigStore(baseDirectory: root), allowEventTap: false,
                             startMonitors: false, preferences: defaults)
        defer {
            state.shutdown()
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try await check(state, root)
    }

    @MainActor
    func testSingleSurvivingFolderUsesDifferentScenesForRenameAndOpenWith() async throws {
        try await withFinderState { state, root in
            let folder = root.appendingPathComponent("folder", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let picked = [root.appendingPathComponent("missing"), folder]
            state.executeRealFileAction("rename", overrideURLs: picked)
            await waitForPresentation()
            XCTAssertEqual(state.selectedScene, .file)
            XCTAssertEqual(state.finderSheet?.content, .batchRename(realURLs: [folder.standardizedFileURL]))

            state.executeRealFileAction("app", overrideURLs: picked)
            await waitForPresentation()
            XCTAssertEqual(state.selectedScene, .folder)
            XCTAssertEqual(state.finderSheet?.content, .openWith(files: [folder.standardizedFileURL]))
            let previous = state.finderSheet?.id

            try FileManager.default.removeItem(at: folder)
            state.executeRealFileAction("rename", overrideURLs: picked)
            await waitForPresentation()
            XCTAssertEqual(state.toastMessage, "所选文件已不存在，无法重命名")
            XCTAssertEqual(state.finderSheet?.id, previous)
        }
    }

    @MainActor
    func testCustomConfirmationPreservesExternalSceneButReadsLocalSceneAtPresentation() async throws {
        try await withFinderState { state, root in
            let action = CustomAction(id: "user-test", name: "测试", type: .appleShortcut, target: "测试")
            state.config.customActions[action.id] = action
            state.config.menu[.space] = [FinderMenuEntry(id: action.id, enabled: false)]
            state.presentCustomMenuActionConfirm(actionID: action.id, sceneRaw: "space", targetDir: root, files: [])
            await waitForPresentation()
            XCTAssertNil(state.finderSheet)
            XCTAssertFalse(state.useRealFilesMode)

            state.config.menu[.space] = [FinderMenuEntry(id: action.id)]
            state.presentCustomMenuActionConfirm(actionID: action.id, sceneRaw: "space", targetDir: root, files: [])
            state.selectedScene = .folder
            await waitForPresentation()
            XCTAssertEqual(state.finderSheet?.content, .customAction(.init(
                action: action, scene: .space, targetDirectory: root, selectedFiles: [])))

            state.executeRealFileAction(action.id)
            state.selectedScene = .many
            await waitForPresentation()
            XCTAssertEqual(state.finderSheet?.content, .customAction(.init(
                action: action, scene: .many, targetDirectory: root.standardizedFileURL, selectedFiles: [])))
        }
    }

    @MainActor
    func testRetiredKeyboardActionIsRejectedForExternalLocalAndStaleFinderRequests() async throws {
        try await withFinderState { state, root in
            let action = CustomAction(id: "old-action", name: "旧动作", type: .shortcut, target: "⌘G")
            state.config.customActions[action.id] = action
            state.config.menu[.space] = [FinderMenuEntry(id: action.id)]
            var openedWindow = false
            state.onRequireMainWindowForSheet = { openedWindow = true }
            state.presentCustomMenuActionConfirm(actionID: action.id, sceneRaw: "space", targetDir: root, files: [])
            await waitForPresentation()
            XCTAssertNil(state.finderSheet)
            XCTAssertFalse(state.useRealFilesMode)
            XCTAssertNotNil(state.toastMessage)

            state.toastMessage = nil
            state.executeRealFileAction(action.id)
            await waitForPresentation()
            XCTAssertNil(state.finderSheet)
            XCTAssertTrue(state.toastMessage?.contains("停用") == true)
            XCTAssertFalse(openedWindow)

            state.toastMessage = nil
            state.executeConfirmedFinderCustomAction(.init(action: action, scene: .space, targetDirectory: root,
                                                           selectedFiles: []))
            XCTAssertTrue(state.toastMessage?.contains("停用") == true)
            XCTAssertNil(state.finderSheet)
        }
    }

    @MainActor
    func testFinderSheetsWaitForWindowAndReplacePreviousRequest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("sample.txt")
        try Data().write(to: file)
        let state = AppState(configStore: ConfigStore(baseDirectory: root), allowEventTap: false, startMonitors: false)
        defer { state.shutdown() }
        var windowRequested = false
        state.onRequireMainWindowForSheet = { windowRequested = true }

        state.presentRealNewFileSheet(directory: root, template: .json)
        XCTAssertTrue(windowRequested)
        XCTAssertNil(state.finderSheet)
        await waitForPresentation()
        XCTAssertEqual(state.finderSheet?.content, .newFile(directory: root, template: .json))

        state.presentRealCreateFolderSheet(directory: root)
        XCTAssertNil(state.finderSheet)
        await waitForPresentation()
        XCTAssertEqual(state.finderSheet?.content, .createFolder(directory: root))

        state.presentRealBatchRenameSheet(urls: [file, root.appendingPathComponent("missing")])
        await waitForPresentation()
        XCTAssertEqual(state.finderSheet?.content, .batchRename(realURLs: [file.standardizedFileURL]))
        state.presentOpenWithAppChooser(urls: [file])
        await waitForPresentation()
        XCTAssertEqual(state.finderSheet?.content, .openWith(files: [file.standardizedFileURL]))
        state.presentCopyContentConfirmSheet(fileURL: file)
        await waitForPresentation()
        XCTAssertEqual(state.finderSheet?.content, .copyContent(fileURL: file))

        let action = CustomAction(id: "user-copy", name: "复制", type: .appleShortcut, target: "复制")
        state.config.customActions[action.id] = action
        state.presentCustomMenuActionConfirm(actionID: action.id, sceneRaw: "file", targetDir: root, files: [file])
        await waitForPresentation()
        XCTAssertEqual(state.finderSheet?.content, .copyContent(fileURL: file))
        state.config.menu[.file]?.append(FinderMenuEntry(id: action.id))
        state.presentCustomMenuActionConfirm(actionID: action.id, sceneRaw: "file", targetDir: root, files: [file])
        await waitForPresentation()
        let confirmation = CustomActionConfirmContext(action: action, scene: .file, targetDirectory: root, selectedFiles: [file])
        XCTAssertEqual(state.finderSheet?.content, .customAction(confirmation))
    }

    @MainActor
    func testFinderActionsPreferPickedItemsOverTheLoadedSelectionAndDirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("picked", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = folder.appendingPathComponent("sample.txt")
        try Data().write(to: file)
        let state = AppState(configStore: ConfigStore(baseDirectory: root), allowEventTap: false, startMonitors: false)
        defer { state.shutdown() }

        func check(_ action: String, picked: [URL]? = nil, expected: FinderSheet.Content) async {
            state.loadRealSelection(urls: [file], targetDirectory: root)
            state.executeRealFileAction(action, overrideURLs: picked)
            await waitForPresentation()
            XCTAssertEqual(state.finderSheet?.content, expected, action)
        }

        await check("text", expected: .newFile(directory: root.standardizedFileURL, template: .plainText))
        await check("md", picked: [file], expected: .newFile(directory: folder, template: .markdown))
        await check("createFolder", picked: [folder], expected: .createFolder(directory: folder))
        await check("rename", expected: .batchRename(realURLs: [file.standardizedFileURL]))
        await check("app", picked: [folder], expected: .openWith(files: [folder.standardizedFileURL]))
    }

    func testLiveFinderUsesWindowDirectoryForCreationButSelectedItemsForPaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = folder.appendingPathComponent("file.txt")
        try Data().write(to: file)

        let selected = FinderSelection(currentDirectory: root, selectedFiles: [file])
        XCTAssertEqual(selected.pathTargets, [file])
        XCTAssertEqual(selected.workingDirectory, root)
        let noWindow = FinderSelection(currentDirectory: nil, selectedFiles: [file])
        XCTAssertNil(noWindow.directory)
        XCTAssertEqual(noWindow.workingDirectory, folder)
        XCTAssertEqual(FinderSelection(currentDirectory: root, selectedFiles: []).pathTargets, [root])
        XCTAssertTrue(FinderSelection(currentDirectory: nil, selectedFiles: []).pathTargets.isEmpty)
    }

    @MainActor
    func testFinderContentHandoffAsksForConfirmationForTheIncomingFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("incoming\nfile.txt")
        try Data("sample".utf8).write(to: file)
        let state = AppState(configStore: ConfigStore(baseDirectory: root), allowEventTap: false, startMonitors: false)
        defer { state.shutdown() }
        state.loadRealSelection(urls: [root])
        let request = FinderActionHandoffPayload(actionID: "content", scene: "file",
                                                 targetDirectory: root.path, selectedPaths: [file.path])
        try deliver(request, to: state.servicesProvider)
        await waitForPresentation()
        XCTAssertEqual(state.finderSheet?.content, .copyContent(fileURL: file.standardizedFileURL))
        XCTAssertEqual(state.realSelectedURLs, [file.standardizedFileURL])
    }

    @MainActor
    func testHandoffDispatchConsumesExactlyOneRequest() async throws {
        let store = ConfigStore(baseDirectory: FileManager.default.temporaryDirectory)
        let provider = MacMouseServicesProvider(configStore: store)
        let request = FinderActionHandoffPayload(actionID: "saveClipboard", scene: "space",
                                                 targetDirectory: store.baseDirectory.path, selectedPaths: [],
                                                 clipboardFormat: .json)
        var received: [FinderFileAction] = []
        provider.onFileAction = { action, context in
            received.append(action)
            XCTAssertEqual(context.targetDirectoryURL?.path, store.baseDirectory.path)
            XCTAssertEqual(context.clipboardFormat, .json)
            XCTAssertTrue(context.requiresUserConfirmation)
        }
        try deliver(request, to: provider, twice: true)
        XCTAssertEqual(received, [.saveClipboard])
    }

    @MainActor
    private func deliver(_ request: FinderActionHandoffPayload, to provider: MacMouseServicesProvider,
                         twice: Bool = false) throws {
        let pb = NSPasteboard(name: .init(MacMouseIPCConstants.handoffPasteboardName(for: request.handoffID)))
        defer { pb.releaseGlobally() }
        let uti = NSPasteboard.PasteboardType(MacMouseIPCConstants.handoffPayloadUTI)
        pb.declareTypes([uti], owner: nil)
        XCTAssertTrue(pb.setData(try JSONEncoder().encode(request), forType: uti))
        let url = try XCTUnwrap(URL(string: "macmouse://finder-action?id=\(request.handoffID)"))
        provider.handleIncomingURL(url)
        if twice { provider.handleIncomingURL(url) }
        XCTAssertNil(pb.data(forType: uti))
    }

    @MainActor
    func testHistorySendsOriginalEntryToBasketAndDoesNotReplaceClipboard() async throws {
        let pb = NSPasteboard.withUniqueName()
        let history = ClipboardHistory(pasteboard: pb)
        defer { history.shutdown(); pb.releaseGlobally() }
        history.setEnabled(true)
        pb.clearContents()
        XCTAssertTrue(pb.setString("first", forType: .string))
        history.recordChanges()
        let entry = try XCTUnwrap(history.results.first)
        pb.clearContents()
        XCTAssertTrue(pb.setString("second", forType: .string))
        var received: [ClipboardContent] = []
        history.onAddToBasket = { received.append($0.content) }
        history.addToBasket(entry)
        history.remove(entry)
        history.addToBasket(entry)
        XCTAssertEqual(received, [.text("first")])
        XCTAssertEqual(pb.string(forType: .string), "second")
    }

    @MainActor
    func testClipboardFileURLsTakePriorityAndSensitiveContentIsSkipped() async throws {
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let urls = ["a.md", "b.png"].map { FileManager.default.temporaryDirectory.appendingPathComponent($0) }
        let items = urls.map { url in
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            item.setString("preview", forType: .string)
            return item
        }
        pb.clearContents()
        XCTAssertTrue(pb.writeObjects(items))
        XCTAssertEqual(ClipboardHistory.readContent(from: pb), .files(urls))
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setString("example", forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        XCTAssertTrue(pb.writeObjects([item]))
        XCTAssertNil(ClipboardHistory.readContent(from: pb))
    }

    @MainActor
    func testMovingThenUndoingUpdatesBasketAndRemembersDirectory() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let target = root.appendingPathComponent("目标", isDirectory: true)
        let suite = "local.macmouse.tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("example.md")
        let other = root.appendingPathComponent("untouched.txt")
        try Data("example".utf8).write(to: source)
        try Data().write(to: other)
        let state = AppState(configStore: ConfigStore(baseDirectory: root), allowEventTap: false,
                             startMonitors: false, preferences: defaults)
        defer { state.shutdown() }
        state.loadRealSelection(urls: [source, other])
        let controller = FileDestinationController(sources: [source], mode: .move, defaults: defaults)
        let basket = FileBasketController(previewURLs: [source, other])
        controller.onMoved = { moved in
            basket.updateAfterMove(moved)
            state.destinations.onMoved?(moved)
        }
        controller.toggleFavorite(target)
        controller.choose(target)
        try await waitUntilReady(controller)
        XCTAssertNotNil(controller.preview)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        controller.confirm()
        try await waitUntilReady(controller)
        let moved = target.appendingPathComponent("example.md")
        XCTAssertEqual(basket.readyURLs(), [moved, other])
        XCTAssertEqual(state.realSelectedURLs, [moved, other])
        XCTAssertEqual(state.realTargetDirectory, target)
        let reopened = FileDestinationController(defaults: defaults)
        XCTAssertTrue(reopened.isFavorite(target))
        XCTAssertEqual(reopened.recent.map(\.path), [target.path])
        controller.previewUndo()
        controller.confirm()
        try await waitUntilReady(controller)
        XCTAssertEqual(basket.readyURLs(), [source, other])
        XCTAssertEqual(state.realSelectedURLs, [source, other])
        XCTAssertEqual(state.realTargetDirectory, root)
        XCTAssertNil(controller.lastMove)
    }

    @MainActor private func waitUntilReady(_ model: FileDestinationController) async throws {
        for _ in 0..<300 {
            if !model.busy { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CocoaError(.fileReadUnknown)
    }
}
