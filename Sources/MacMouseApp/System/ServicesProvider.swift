import AppKit
import Darwin
import FinderSync
import Foundation
import MacMouseCore

/// Handles:
/// 1. Publishing non-sensitive FinderSync menu snapshots via a local named NSPasteboard (sandbox-safe, never touches .general or /tmp).
/// 2. Consuming one-shot random-UUID local named NSPasteboard handoffs launched via `macmouse://finder-action?id=<uuid>` with strict validation & deduplication.
/// 3. macOS NSServices ("服务") fallback delivery with re-entrancy protection.
/// Security invariant: NEVER auto-writes/auto-renames files, NEVER auto-reads arbitrary file contents,
/// and NEVER auto-executes custom shortcuts/apps/URLs/scripts from external payloads without visible host confirmation.
@MainActor
public final class MacMouseServicesProvider: NSObject {
    public var onCopyText: ((String, String) -> Void)?
    public var onOpenNewFileForDirectory: ((URL, NewFileTemplate) -> Void)?
    public var onOpenBatchRenameForFiles: (([URL]) -> Void)?
    public var onOpenCreateFolderForDirectory: ((URL) -> Void)?
    public var onOpenWithAppChooser: (([URL]) -> Void)?
    public var onRequestCopyContentConfirm: ((URL) -> Void)?
    public var onRequestCustomMenuActionConfirm: ((String, String, URL?, [URL]) -> Void)?
    public var onValidationRejected: ((String) -> Void)?
    var onFileAction: ((FinderFileAction, ValidatedFinderHandoff) -> Void)?

    private let configStore: ConfigStore
    private var processedHandoffIDs: [String] = []
    private var processedHandoffSet: Set<String> = []
    private var isHandlingServiceCall = false

    public init(configStore: ConfigStore) {
        self.configStore = configStore
        super.init()
    }

    private var extensionURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/PlugIns/FinderSync.appex", isDirectory: true)
    }

    /// An extension may disappear after an OS permission change even while
    /// FinderSync reports it as enabled. Check the live process and build.
    public func finderSyncStatus() -> FinderSyncRuntimeStatus {
        let pb = NSPasteboard(name: .init(MacMouseIPCConstants.runtimePasteboardName))
        let type = NSPasteboard.PasteboardType(MacMouseIPCConstants.runtimeUTI)
        guard let data = pb.data(forType: type),
              let reports = FinderSyncRuntimeReport.decode(data),
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
            return .offline
        }
        let expected = extensionURL.appendingPathComponent("Contents/MacOS/FinderSync")
            .resolvingSymlinksInPath().path
        return FinderSyncRuntimeReport.current(in: reports, build: build) { pid in
            var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN) * 4)
            let size = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            return size > 0 && String(decoding: buffer.prefix(Int(size)), as: UTF8.self) == expected
        }
    }

    private enum ReconnectError: LocalizedError {
        case notEnabled, registration, noReply, noSnapshot
        var errorDescription: String? {
            switch self {
            case .notEnabled: "请先在系统设置中启用 Mouseaim 访达扩展。"
            case .registration: "未能注册当前应用内的访达扩展。"
            case .noReply: "访达未响应。请在扩展设置中关闭再打开 Mouseaim。"
            case .noSnapshot: "扩展未读到菜单设置。请再次右键点按后刷新。"
            }
        }
    }

    /// Register this bundle only, on startup recovery or request. Do not toggle the
    /// user's election or restart Finder. Registration alone isn't success.
    public func reconnectFinderSync() async throws {
        guard FIFinderSyncController.isExtensionEnabled else { throw ReconnectError.notEnabled }
        let url = extensionURL
        guard Bundle(url: url)?.bundleIdentifier == MacMouseIPCConstants.finderSyncBundleIdentifier else {
            throw ReconnectError.registration
        }
        let registered = try await Task.detached(priority: .userInitiated) {
            let tool = Process()
            tool.executableURL = URL(fileURLWithPath: "/usr/bin/pluginkit")
            tool.arguments = ["-a", url.path]
            tool.standardOutput = FileHandle.nullDevice
            tool.standardError = FileHandle.nullDevice
            try tool.run()
            tool.waitUntilExit()
            return tool.terminationStatus == 0
        }.value
        guard registered else { throw ReconnectError.registration }
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(200))
            switch finderSyncStatus() {
            case .ready, .serving: return
            case .offline, .snapshotUnavailable: continue
            }
        }
        if finderSyncStatus() == .snapshotUnavailable { throw ReconnectError.noSnapshot }
        throw ReconnectError.noReply
    }

    public func publishMenuSnapshot(from configuration: MacMouseConfiguration) {
        guard let data = try? configStore.encodeMenuSnapshot(from: configuration) else { return }
        let pb = NSPasteboard(name: NSPasteboard.Name(MacMouseIPCConstants.menuSnapshotPasteboardName))
        pb.clearContents()
        let type = NSPasteboard.PasteboardType(MacMouseIPCConstants.menuSnapshotUTI)
        pb.declareTypes([type], owner: nil)
        pb.setData(data, forType: type)
    }

    public func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == MacMouseIPCConstants.urlScheme,
              url.host?.lowercased() == "finder-action",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let handoffID = components.queryItems?.first(where: { $0.name == "id" })?.value else {
            onValidationRejected?("收到无效的外部唤起链接，已忽略。")
            return
        }
        consumeOneShotHandoff(id: handoffID)
    }

    public func consumeOneShotHandoff(id handoffID: String) {
        let normalizedID = handoffID.uppercased()
        guard UUID(uuidString: normalizedID) != nil else {
            onValidationRejected?(FinderHandoffValidationError.invalidHandoffID.localizedDescription)
            return
        }
        if processedHandoffSet.contains(normalizedID) {
            return
        }

        let pbName = NSPasteboard.Name(MacMouseIPCConstants.handoffPasteboardName(for: handoffID))
        let pb = NSPasteboard(name: pbName)
        let type = NSPasteboard.PasteboardType(MacMouseIPCConstants.handoffPayloadUTI)
        let rawData = pb.data(forType: type)
        pb.clearContents()

        guard let rawData,
              let payload = try? JSONDecoder().decode(FinderActionHandoffPayload.self, from: rawData) else {
            onValidationRejected?(FinderHandoffValidationError.expiredPayload.localizedDescription)
            return
        }

        do {
            let validated = try FinderHandoffValidator.validate(payload: payload, expectedHandoffID: handoffID)
            recordProcessedID(normalizedID)
            dispatchValidatedHandoff(validated)
        } catch {
            onValidationRejected?(error.localizedDescription)
        }
    }

    private func dispatchValidatedHandoff(_ handoff: ValidatedFinderHandoff) {
        let urls = handoff.selectedFileURLs
        let targetDir = handoff.targetDirectoryURL

        if handoff.requestKind == .customMenuAction {
            // Host validates against local config & enabled menu state and shows confirmation UI.
            onRequestCustomMenuActionConfirm?(handoff.actionID, handoff.scene, targetDir, urls)
            return
        }

        if let action = FinderFileAction(rawValue: handoff.actionID) {
            onFileAction?(action, handoff)
            return
        }

        switch handoff.actionID {
        case "path":
            let targets = urls.isEmpty ? (targetDir.map { [$0] } ?? []) : urls
            guard !targets.isEmpty else { return }
            let text = FinderFileOperations.formatPaths(targets)
            writeToGeneralPasteboard(text)
            onCopyText?(text, "已复制 \(targets.count) 条完整路径")

        case "filename":
            guard !urls.isEmpty else { return }
            let text = FinderFileOperations.formatFileNames(urls)
            writeToGeneralPasteboard(text)
            onCopyText?(text, "已复制 \(urls.count) 个文件名")

        case "stem":
            guard !urls.isEmpty else { return }
            let text = FinderFileOperations.formatStems(urls)
            writeToGeneralPasteboard(text)
            onCopyText?(text, "已复制不含扩展名的文件名")

        case "content":
            // Never auto-read arbitrary files from external handoff; require explicit user confirmation.
            if let first = urls.first {
                onRequestCopyContentConfirm?(first)
            }

        case "new", "md", "text":
            guard let dir = targetDir else { return }
            let template: NewFileTemplate = handoff.actionID == "text" ? .plainText : .markdown
            onOpenNewFileForDirectory?(dir, template)

        case "createFolder":
            guard let dir = targetDir else { return }
            onOpenCreateFolderForDirectory?(dir)

        case "rename":
            guard !urls.isEmpty else { return }
            onOpenBatchRenameForFiles?(urls)

        case "terminal":
            if let dir = targetDir {
                Self.openInTerminal(directory: dir)
            }

        case "app":
            if !urls.isEmpty {
                onOpenWithAppChooser?(urls)
            }

        default:
            onValidationRejected?("已拦截非白名单动作：\(handoff.actionID)")
        }
    }

    private func recordProcessedID(_ id: String) {
        processedHandoffSet.insert(id)
        processedHandoffIDs.append(id)
        if processedHandoffIDs.count > 200 {
            let removed = processedHandoffIDs.removeFirst()
            processedHandoffSet.remove(removed)
        }
    }

    // MARK: - NSServices selectors declared in Info.plist

    @objc public func copyFullPaths(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = extractExistingFileURLs(from: pboard)
        guard !urls.isEmpty else {
            error.pointee = "未检测到存在的选中文件或文件夹。"
            return
        }
        let text = FinderFileOperations.formatPaths(urls)
        writeToGeneralPasteboard(text)
        onCopyText?(text, "已通过「服务」复制 \(urls.count) 条完整路径")
    }

    @objc public func copyFileNames(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = extractExistingFileURLs(from: pboard)
        guard !urls.isEmpty else {
            error.pointee = "未检测到存在的选中文件或文件夹。"
            return
        }
        let text = FinderFileOperations.formatFileNames(urls)
        writeToGeneralPasteboard(text)
        onCopyText?(text, "已通过「服务」复制 \(urls.count) 个文件名")
    }

    @objc public func openNewFileSheet(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard !isHandlingServiceCall else { return }
        isHandlingServiceCall = true
        defer { isHandlingServiceCall = false }

        let urls = extractExistingFileURLs(from: pboard)
        guard let dir = FinderSelection.existingDirectory(for: urls.first) else {
            error.pointee = "请选择一个存在的文件夹或文件。"
            return
        }
        onOpenNewFileForDirectory?(dir, .markdown)
    }

    @objc public func openBatchRenameSheet(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard !isHandlingServiceCall else { return }
        isHandlingServiceCall = true
        defer { isHandlingServiceCall = false }

        let urls = extractExistingFileURLs(from: pboard)
        guard !urls.isEmpty else {
            error.pointee = "请选择要重命名的有效文件。"
            return
        }
        onOpenBatchRenameForFiles?(urls)
    }

    private func extractExistingFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] else {
            return []
        }
        let fm = FileManager.default
        return objects
            .map(\.standardizedFileURL)
            .filter { $0.isFileURL && fm.fileExists(atPath: $0.path) }
    }

    private func writeToGeneralPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    public static func openInTerminal(directory: URL) {
        let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([directory], withApplicationAt: terminalURL, configuration: config)
    }
}
