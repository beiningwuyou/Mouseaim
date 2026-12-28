import Foundation

/// Extension-safe shared types & validation helpers compiled by BOTH MacMouseCore and FinderSyncExtension.
/// Uses local named NSPasteboards (never NSPasteboard.general, never /tmp, never App Group) for sandbox-safe IPC.
public enum MacMouseIPCConstants {
    public static let urlScheme = "macmouse"
    public static let hostBundleIdentifier = "local.macmouse.app"
    public static let finderSyncBundleIdentifier = "local.macmouse.app.FinderSync"

    /// Local named pasteboard carrying ONLY non-sensitive menu snapshot (action IDs, display titles, enabled, level, isCustom).
    public static let menuSnapshotPasteboardName = "local.macmouse.menu-snapshot.v1"
    public static let runtimePasteboardName = "local.macmouse.finder-runtime.v1"
    public static let runtimeUTI = "local.macmouse.finder-runtime.json"
    /// Prefix for one-shot random-UUID local named pasteboard carrying short-TTL Finder selection context.
    public static let handoffPasteboardPrefix = "local.macmouse.handoff."
    public static let handoffPayloadUTI = "local.macmouse.handoff-payload.json"
    public static let menuSnapshotUTI = "local.macmouse.menu-snapshot.json"
    public static let defaultHandoffTTLSeconds: TimeInterval = 60.0

    public static func handoffPasteboardName(for id: String) -> String {
        handoffPasteboardPrefix + id
    }
}

/// An enabled PlugInKit election can survive a disconnected Finder session.
/// The extension reports its lifecycle, without sending paths or selections.
public enum FinderSyncRuntimeStatus: String, Codable, Equatable, Sendable {
    case offline, ready, serving, snapshotUnavailable
}

public struct FinderSyncRuntimeReport: Codable, Equatable, Sendable {
    public let pid: Int32
    public let build: String
    public let status: FinderSyncRuntimeStatus

    public init(pid: Int32, build: String, status: FinderSyncRuntimeStatus) {
        self.pid = pid
        self.build = build
        self.status = status
    }

    public static func decode(_ data: Data) -> [Self]? {
        guard data.count <= 8192 else { return nil }
        return try? JSONDecoder().decode([Self].self, from: data)
    }

    // Finder and separate Open/Save panels can each host a different instance.
    // Keep reports bounded, and never let a new dialog hide Finder's receipt.
    public func replacingPrevious(in reports: [Self]) -> [Self] {
        let others = reports.filter { $0.pid != pid && $0.build == build }
        return [self] + others.prefix(15)
    }

    public static func current(
        in reports: [Self], build: String, isLive: (Int32) -> Bool
    ) -> FinderSyncRuntimeStatus {
        var best: FinderSyncRuntimeStatus = .offline
        for report in reports.prefix(16) where report.pid > 0 && report.build == build && isLive(report.pid) {
            switch report.status {
            case .serving: return .serving
            case .snapshotUnavailable: best = .snapshotUnavailable
            case .ready where best == .offline: best = .ready
            default: break
            }
        }
        return best
    }
}

public enum FinderHandoffRequestKind: String, Codable, Equatable, Sendable {
    case builtin
    case customMenuAction
}

/// The Finder extension shares this contract with the host. Paths and clipboard
/// data never appear in a menu snapshot or in a launch URL.
public enum FinderFileAction: String, CaseIterable, Sendable {
    case clipboard, saveClipboard, favorites, addToBasket, moveTo, copyTo

    public var needsSelection: Bool {
        switch self {
        case .addToBasket, .moveTo, .copyTo: true
        case .clipboard, .saveClipboard, .favorites: false
        }
    }

    public func supports(scene: String) -> Bool {
        switch self {
        case .clipboard: scene == "space"
        case .saveClipboard: scene == "space" || scene == "folder"
        case .favorites: true
        case .addToBasket, .moveTo, .copyTo: scene != "space"
        }
    }
}

public enum FinderClipboardFormat: String, Codable, Sendable {
    case png, jpg, webp, txt, md, json, csv, html, webloc, custom, files

    public var title: String {
        switch self {
        case .png: "PNG 图片"
        case .jpg: "JPEG 图片"
        case .webp: "WebP 图片"
        case .txt: "TXT 文本"
        case .md: "Markdown 文档"
        case .json: "JSON 文件"
        case .csv: "CSV 表格"
        case .html: "HTML 文件"
        case .webloc: "网址快捷方式"
        case .custom: "自定义格式…"
        case .files: "复制文件到此处…"
        }
    }
}

public struct FinderSyncMenuItemSnapshot: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var enabled: Bool
    public var level: String // "main" or "more"
    public var isCustom: Bool

    public init(id: String, title: String, enabled: Bool, level: String, isCustom: Bool = false) {
        self.id = id
        self.title = title
        self.enabled = enabled
        self.level = level
        self.isCustom = isCustom
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, enabled, level, isCustom
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        enabled = try c.decode(Bool.self, forKey: .enabled)
        level = try c.decode(String.self, forKey: .level)
        isCustom = try c.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
    }
}

public struct FinderSyncMenuSnapshot: Codable, Equatable, Sendable {
    public var updatedAt: TimeInterval
    public var enabled: Bool
    public var scenes: [String: [FinderSyncMenuItemSnapshot]]

    public init(
        updatedAt: TimeInterval = Date().timeIntervalSince1970,
        enabled: Bool = true,
        scenes: [String: [FinderSyncMenuItemSnapshot]]
    ) {
        self.updatedAt = updatedAt
        self.enabled = enabled
        self.scenes = scenes
    }

    public static var fallback: FinderSyncMenuSnapshot {
        FinderSyncMenuSnapshot(
            enabled: true,
            scenes: [
                "space": [
                    .init(id: "new", title: "新建文件", enabled: true, level: "main"),
                    .init(id: "path", title: "复制完整路径", enabled: true, level: "main"),
                    .init(id: "terminal", title: "在终端中打开", enabled: true, level: "main")
                ],
                "file": [
                    .init(id: "path", title: "复制完整路径", enabled: true, level: "main"),
                    .init(id: "filename", title: "复制文件名", enabled: true, level: "main"),
                    .init(id: "app", title: "打开方式", enabled: true, level: "main")
                ],
                "folder": [
                    .init(id: "path", title: "复制完整路径", enabled: true, level: "main"),
                    .init(id: "filename", title: "复制文件名", enabled: true, level: "main"),
                    .init(id: "terminal", title: "在终端中打开", enabled: true, level: "main")
                ],
                "many": [
                    .init(id: "path", title: "复制完整路径", enabled: true, level: "main"),
                    .init(id: "filename", title: "复制文件名", enabled: true, level: "main"),
                    .init(id: "rename", title: "批量重命名", enabled: true, level: "main")
                ]
            ]
        )
    }
}

public struct FinderActionHandoffPayload: Codable, Equatable, Sendable {
    public var handoffID: String
    public var requestKind: FinderHandoffRequestKind
    public var actionID: String
    public var scene: String
    public var targetDirectory: String?
    public var selectedPaths: [String]
    public var createdAt: TimeInterval
    public var clipboardFormat: FinderClipboardFormat?

    public init(
        handoffID: String = UUID().uuidString,
        requestKind: FinderHandoffRequestKind = .builtin,
        actionID: String,
        scene: String,
        targetDirectory: String?,
        selectedPaths: [String],
        createdAt: TimeInterval = Date().timeIntervalSince1970,
        clipboardFormat: FinderClipboardFormat? = nil
    ) {
        self.handoffID = handoffID
        self.requestKind = requestKind
        self.actionID = actionID
        self.scene = scene
        self.targetDirectory = targetDirectory
        self.selectedPaths = selectedPaths
        self.createdAt = createdAt
        self.clipboardFormat = clipboardFormat
    }

    private enum CodingKeys: String, CodingKey {
        case handoffID, requestKind, actionID, scene, targetDirectory, selectedPaths, createdAt, clipboardFormat
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        handoffID = try c.decode(String.self, forKey: .handoffID)
        requestKind = try c.decodeIfPresent(FinderHandoffRequestKind.self, forKey: .requestKind) ?? .builtin
        actionID = try c.decode(String.self, forKey: .actionID)
        scene = try c.decode(String.self, forKey: .scene)
        targetDirectory = try c.decodeIfPresent(String.self, forKey: .targetDirectory)
        selectedPaths = try c.decode([String].self, forKey: .selectedPaths)
        createdAt = try c.decode(TimeInterval.self, forKey: .createdAt)
        clipboardFormat = try c.decodeIfPresent(FinderClipboardFormat.self, forKey: .clipboardFormat)
    }

    /// Strict allowlist of built-in Finder actions accepted over external handoff.
    public static let allowedHandoffActionIDs: Set<String> = Set([
        "path", "filename", "stem", "content",
        "new", "md", "text", "rename", "terminal", "app", "createFolder"
    ]).union(FinderFileAction.allCases.map(\.rawValue))

    /// Built-in actions that MUST present a visible user confirmation/picker sheet in the host app
    /// (never auto-write, auto-rename, auto-read arbitrary file contents, or auto-launch apps).
    public static let confirmationRequiredBuiltInActionIDs: Set<String> = [
        "new", "md", "text", "rename", "createFolder", "content", "app", "saveClipboard", "moveTo", "copyTo"
    ]

    public static func isValidOpaqueCustomActionID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 64 else { return false }
        return id.unicodeScalars.allSatisfy { scalar in
            (scalar >= "A" && scalar <= "Z")
                || (scalar >= "a" && scalar <= "z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "-"
                || scalar == "_"
        }
    }

    public var requiresUserConfirmation: Bool {
        switch requestKind {
        case .customMenuAction:
            return true
        case .builtin:
            return Self.confirmationRequiredBuiltInActionIDs.contains(actionID)
        }
    }
}

public enum FinderHandoffValidationError: Error, LocalizedError, Equatable, Sendable {
    case invalidHandoffID
    case mismatchedHandoffID
    case expiredPayload
    case disallowedAction(String)
    case invalidScene(String)
    case staleSelectionInBlankSpace
    case unsafeOrNonExistentPath(String)
    case missingTargetDirectory
    case missingSelectedFiles
    case duplicateHandoffID

    public var errorDescription: String? {
        switch self {
        case .invalidHandoffID, .mismatchedHandoffID:
            return "外部交接编号无效，已拒绝处理。"
        case .expiredPayload:
            return "访达交接上下文已过期，请重新从访达触发。"
        case .disallowedAction(let act):
            return "出于安全限制，不允许从外部交接直接执行动作「\(act)」。"
        case .invalidScene(let sc):
            return "无法识别的访达场景：\(sc)。"
        case .staleSelectionInBlankSpace:
            return "空白处菜单携带了无效旧选区，已拒绝处理。"
        case .unsafeOrNonExistentPath(let path):
            return "路径无效或不存在于本地磁盘：\(path)"
        case .missingTargetDirectory:
            return "未提供有效的目标目录。"
        case .missingSelectedFiles:
            return "未提供有效的选中文件。"
        case .duplicateHandoffID:
            return "该访达交接请求已处理，已跳过重复执行。"
        }
    }
}

public struct ValidatedFinderHandoff: Equatable, Sendable {
    public let handoffID: String
    public let requestKind: FinderHandoffRequestKind
    public let actionID: String
    public let scene: String
    public let targetDirectoryURL: URL?
    public let selectedFileURLs: [URL]
    public let requiresUserConfirmation: Bool
    public let clipboardFormat: FinderClipboardFormat?

    public init(
        handoffID: String,
        requestKind: FinderHandoffRequestKind = .builtin,
        actionID: String,
        scene: String,
        targetDirectoryURL: URL?,
        selectedFileURLs: [URL],
        requiresUserConfirmation: Bool,
        clipboardFormat: FinderClipboardFormat? = nil
    ) {
        self.handoffID = handoffID
        self.requestKind = requestKind
        self.actionID = actionID
        self.scene = scene
        self.targetDirectoryURL = targetDirectoryURL
        self.selectedFileURLs = selectedFileURLs
        self.requiresUserConfirmation = requiresUserConfirmation
        self.clipboardFormat = clipboardFormat
    }
}

public enum FinderHandoffValidator {
    private static let validScenes: Set<String> = ["space", "file", "folder", "many"]

    public static func validate(
        payload: FinderActionHandoffPayload,
        expectedHandoffID: String,
        now: TimeInterval = Date().timeIntervalSince1970,
        maxAgeSeconds: TimeInterval = MacMouseIPCConstants.defaultHandoffTTLSeconds,
        fileManager: FileManager = .default
    ) throws -> ValidatedFinderHandoff {
        guard UUID(uuidString: expectedHandoffID) != nil,
              UUID(uuidString: payload.handoffID) != nil else {
            throw FinderHandoffValidationError.invalidHandoffID
        }
        guard payload.handoffID.caseInsensitiveCompare(expectedHandoffID) == .orderedSame else {
            throw FinderHandoffValidationError.mismatchedHandoffID
        }
        guard abs(now - payload.createdAt) <= maxAgeSeconds else {
            throw FinderHandoffValidationError.expiredPayload
        }

        switch payload.requestKind {
        case .builtin:
            guard FinderActionHandoffPayload.allowedHandoffActionIDs.contains(payload.actionID) else {
                throw FinderHandoffValidationError.disallowedAction(payload.actionID)
            }
        case .customMenuAction:
            guard FinderActionHandoffPayload.isValidOpaqueCustomActionID(payload.actionID) else {
                throw FinderHandoffValidationError.disallowedAction(payload.actionID)
            }
        }

        guard validScenes.contains(payload.scene) else {
            throw FinderHandoffValidationError.invalidScene(payload.scene)
        }
        if payload.clipboardFormat != nil && (payload.requestKind != .builtin || payload.actionID != "saveClipboard") {
            throw FinderHandoffValidationError.disallowedAction(payload.actionID)
        }

        // Blank-space menu MUST NEVER carry stale selected paths!
        if payload.scene == "space" && !payload.selectedPaths.isEmpty {
            throw FinderHandoffValidationError.staleSelectionInBlankSpace
        }

        // Validate all selected paths first so targetDirectory can safely check membership if targetedURL() was a clicked file.
        var validatedFiles: [URL] = []
        validatedFiles.reserveCapacity(payload.selectedPaths.count)
        for rawPath in payload.selectedPaths {
            let (url, _) = try validateExistingLocalPath(rawPath, fileManager: fileManager)
            validatedFiles.append(url)
        }
        let validatedFilePathSet = Set(validatedFiles.map(\.path))

        var validatedDir: URL? = nil
        if let rawDir = payload.targetDirectory, !rawDir.isEmpty {
            let (url, isDir) = try validateExistingLocalPath(rawDir, fileManager: fileManager)
            if isDir {
                validatedDir = url
            } else if (payload.scene == "file" || payload.scene == "many") && validatedFilePathSet.contains(url.path) {
                // FIFinderSyncController.targetedURL() returns the clicked file in item menus:
                // normalize safely to its parent directory when the file is part of this validated selection.
                let parent = url.deletingLastPathComponent().standardizedFileURL
                var parentIsDir: ObjCBool = false
                guard fileManager.fileExists(atPath: parent.path, isDirectory: &parentIsDir), parentIsDir.boolValue else {
                    throw FinderHandoffValidationError.unsafeOrNonExistentPath(rawDir)
                }
                validatedDir = parent
            } else {
                throw FinderHandoffValidationError.unsafeOrNonExistentPath(rawDir)
            }
        }

        if payload.scene == "space" && validatedDir == nil {
            throw FinderHandoffValidationError.missingTargetDirectory
        }
        if payload.scene == "folder" && validatedDir == nil {
            if let first = validatedFiles.first {
                var isDir: ObjCBool = false
                if fileManager.fileExists(atPath: first.path, isDirectory: &isDir), isDir.boolValue {
                    validatedDir = first
                }
            }
            if validatedDir == nil {
                throw FinderHandoffValidationError.missingTargetDirectory
            }
        }
        if (payload.scene == "file" || payload.scene == "many") && validatedDir == nil, let first = validatedFiles.first {
            let parent = first.deletingLastPathComponent().standardizedFileURL
            var parentIsDir: ObjCBool = false
            if fileManager.fileExists(atPath: parent.path, isDirectory: &parentIsDir), parentIsDir.boolValue {
                validatedDir = parent
            }
        }

        if payload.requestKind == .builtin {
            if let action = FinderFileAction(rawValue: payload.actionID) {
                guard action.supports(scene: payload.scene) else {
                    throw FinderHandoffValidationError.invalidScene(payload.scene)
                }
                if action.needsSelection && validatedFiles.isEmpty {
                    throw FinderHandoffValidationError.missingSelectedFiles
                }
                if action == .saveClipboard, payload.scene == "folder",
                   validatedFiles.count != 1 || validatedFiles.first?.path != validatedDir?.path {
                    throw FinderHandoffValidationError.missingTargetDirectory
                }
            }
            if payload.actionID == "rename" && validatedFiles.isEmpty {
                throw FinderHandoffValidationError.missingSelectedFiles
            }
            if ["new", "md", "text", "createFolder", "terminal"].contains(payload.actionID) && validatedDir == nil {
                throw FinderHandoffValidationError.missingTargetDirectory
            }
        }

        return ValidatedFinderHandoff(
            handoffID: payload.handoffID,
            requestKind: payload.requestKind,
            actionID: payload.actionID,
            scene: payload.scene,
            targetDirectoryURL: validatedDir,
            selectedFileURLs: validatedFiles,
            requiresUserConfirmation: payload.requiresUserConfirmation,
            clipboardFormat: payload.clipboardFormat
        )
    }

    private static func validateExistingLocalPath(
        _ rawPath: String,
        fileManager: FileManager
    ) throws -> (URL, Bool) {
        guard rawPath.hasPrefix("/"),
              !rawPath.contains("\0") else {
            throw FinderHandoffValidationError.unsafeOrNonExistentPath(rawPath)
        }
        let components = (rawPath as NSString).pathComponents
        if components.contains("..") {
            throw FinderHandoffValidationError.unsafeOrNonExistentPath(rawPath)
        }
        let url = URL(fileURLWithPath: rawPath).standardizedFileURL
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir) else {
            throw FinderHandoffValidationError.unsafeOrNonExistentPath(rawPath)
        }
        return (url, isDir.boolValue)
    }
}
