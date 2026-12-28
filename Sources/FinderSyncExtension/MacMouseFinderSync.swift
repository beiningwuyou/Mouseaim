import AppKit
import FinderSync
import Foundation
import UniformTypeIdentifiers

/// Sandbox-safe FinderSync extension:
/// - Reads the menu snapshot from a named NSPasteboard. Only checks advertised
///   format identifiers on the general pasteboard for the Save submenu.
/// - Properly normalizes targetedURL() (which macOS sets to the clicked file in item menus!)
/// - Handles read-only clipboard actions (path, filename, stem) directly inside the extension
/// - Hands off built-in interactive actions & configured custom menu actions via a one-shot random-UUID
///   named NSPasteboard + `macmouse://finder-action?id=<uuid>` URL (host validates against local config & shows confirmation UI).
@objc(MacMouseFinderSync)
public final class MacMouseFinderSync: FIFinderSync {
    private var lastRuntimeStatus: FinderSyncRuntimeStatus?
    private var lastRuntimeChange: Int?
    private var lastKnownSnapshot: FinderSyncMenuSnapshot?
    private var actionTag = 0
    private var pendingActions: [Int: MenuPayload] = [:]
    private struct MenuPayload {
        let requestKind: FinderHandoffRequestKind
        let actionID: String
        let scene: String
        let targetDirectory: String?
        let selectedPaths: [String]
        let clipboardFormat: FinderClipboardFormat?
    }

    public override init() {
        super.init()
        updateVolumes()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(self, selector: #selector(volumesChanged(_:)), name: name, object: nil)
        }
        report(.ready)
    }

    @objc private func volumesChanged(_ notification: Notification) {
        updateVolumes()
    }

    private func updateVolumes() {
        var roots = Set(FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]
        ) ?? [])
        roots.insert(URL(fileURLWithPath: "/", isDirectory: true))
        FIFinderSyncController.default().directoryURLs = roots
    }

    private func report(_ status: FinderSyncRuntimeStatus) {
        let pb = NSPasteboard(name: .init(MacMouseIPCConstants.runtimePasteboardName))
        guard status != lastRuntimeStatus || pb.changeCount != lastRuntimeChange,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return }
        let type = NSPasteboard.PasteboardType(MacMouseIPCConstants.runtimeUTI)
        let old = pb.data(forType: type).flatMap(FinderSyncRuntimeReport.decode) ?? []
        let receipt = FinderSyncRuntimeReport(pid: ProcessInfo.processInfo.processIdentifier,
                                              build: build, status: status)
        guard let data = try? JSONEncoder().encode(receipt.replacingPrevious(in: old)) else { return }
        let change = pb.declareTypes([type], owner: nil)
        if pb.setData(data, forType: type) {
            lastRuntimeStatus = status
            lastRuntimeChange = change
        }
    }

    public override func menu(for menuKind: FIMenuKind) -> NSMenu {
        let menu = NSMenu(title: "Mouseaim")
        let loaded = loadMenuSnapshot()
        if let loaded { lastKnownSnapshot = loaded }
        let snapshot = loaded ?? lastKnownSnapshot ?? .fallback
        if loaded == nil { report(.snapshotUnavailable) }
        // Finder can proxy NSMenuItem through XPC. Avoid archiving a custom
        // representedObject and resolve actions locally by the item's tag.
        pendingActions.removeAll(keepingCapacity: true)
        guard snapshot.enabled else { return menu }

        let controller = FIFinderSyncController.default()
        let rawTargetedURL = controller.targetedURL()?.standardizedFileURL
        var rawSelectedURLs = (controller.selectedItemURLs() ?? []).map(\.standardizedFileURL)
        if rawSelectedURLs.isEmpty,
           menuKind == .contextualMenuForItems || menuKind == .contextualMenuForSidebar,
           let rawTargetedURL {
            rawSelectedURLs = [rawTargetedURL]
        }

        let scene: String
        let effectiveSelectedPaths: [String]
        let normalizedTargetDirectory: String?

        switch menuKind {
        case .contextualMenuForContainer:
            // Blank-space menu MUST use targeted container directory and NEVER inherit stale selections.
            scene = "space"
            effectiveSelectedPaths = []
            normalizedTargetDirectory = rawTargetedURL.flatMap { isDirectory($0) ? $0.path : $0.deletingLastPathComponent().path }

        case .contextualMenuForItems, .contextualMenuForSidebar, .toolbarItemMenu:
            if rawSelectedURLs.isEmpty {
                scene = "space"
                effectiveSelectedPaths = []
                normalizedTargetDirectory = rawTargetedURL.flatMap { isDirectory($0) ? $0.path : $0.deletingLastPathComponent().path }
            } else if rawSelectedURLs.count > 1 {
                scene = "many"
                effectiveSelectedPaths = rawSelectedURLs.map(\.path)
                // targetedURL() may be the clicked file; normalize to a real directory (parent of first selected file).
                if let targeted = rawTargetedURL, isDirectory(targeted) {
                    normalizedTargetDirectory = targeted.path
                } else {
                    normalizedTargetDirectory = rawSelectedURLs[0].deletingLastPathComponent().standardizedFileURL.path
                }
            } else {
                let singleURL = rawSelectedURLs[0]
                if isDirectory(singleURL) {
                    scene = "folder"
                    effectiveSelectedPaths = [singleURL.path]
                    normalizedTargetDirectory = singleURL.path
                } else {
                    scene = "file"
                    effectiveSelectedPaths = [singleURL.path]
                    normalizedTargetDirectory = singleURL.deletingLastPathComponent().standardizedFileURL.path
                }
            }

        @unknown default:
            if rawSelectedURLs.isEmpty {
                scene = "space"
                effectiveSelectedPaths = []
                normalizedTargetDirectory = rawTargetedURL.flatMap { isDirectory($0) ? $0.path : $0.deletingLastPathComponent().path }
            } else {
                scene = rawSelectedURLs.count > 1 ? "many" : "file"
                effectiveSelectedPaths = rawSelectedURLs.map(\.path)
                normalizedTargetDirectory = rawSelectedURLs[0].deletingLastPathComponent().standardizedFileURL.path
            }
        }

        let items = (snapshot.scenes[scene] ?? []).filter { entry in
            guard entry.enabled else { return false }
            if entry.isCustom {
                return FinderActionHandoffPayload.isValidOpaqueCustomActionID(entry.id)
            }
            if let action = FinderFileAction(rawValue: entry.id) {
                return action.supports(scene: scene) && (!action.needsSelection || !effectiveSelectedPaths.isEmpty)
            }
            return FinderActionHandoffPayload.allowedHandoffActionIDs.contains(entry.id)
        }
        guard !items.isEmpty else { return menu }

        let mainItems = items.filter { $0.level != "more" }
        let moreItems = items.filter { $0.level == "more" }

        for entry in mainItems {
            menu.addItem(makeMenuItem(
                entry: entry,
                scene: scene,
                targetDirectory: normalizedTargetDirectory,
                selectedPaths: effectiveSelectedPaths
            ))
        }

        if !moreItems.isEmpty {
            let subRoot = NSMenuItem(title: "更多操作", action: nil, keyEquivalent: "")
            let subMenu = NSMenu(title: "更多操作")
            for entry in moreItems {
                subMenu.addItem(makeMenuItem(
                    entry: entry,
                    scene: scene,
                    targetDirectory: normalizedTargetDirectory,
                    selectedPaths: effectiveSelectedPaths
                ))
            }
            subRoot.submenu = subMenu
            menu.addItem(subRoot)
        }

        if loaded != nil { report(.serving) }
        return menu
    }

    private func isDirectory(_ url: URL) -> Bool {
        if let dir = try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory {
            return dir
        }
        if url.hasDirectoryPath { return true }
        var flag: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &flag) && flag.boolValue
    }

    private func makeMenuItem(
        entry: FinderSyncMenuItemSnapshot,
        scene: String,
        targetDirectory: String?,
        selectedPaths: [String],
        format: FinderClipboardFormat? = nil
    ) -> NSMenuItem {
        if !entry.isCustom, entry.id == "saveClipboard", format == nil {
            let formats = clipboardFormats()
            if !formats.isEmpty {
                let parent = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
                let submenu = NSMenu(title: entry.title)
                for choice in formats {
                    submenu.addItem(makeMenuItem(entry: entry, scene: scene, targetDirectory: targetDirectory,
                                                 selectedPaths: selectedPaths, format: choice))
                }
                parent.submenu = submenu
                return parent
            }
        }
        let item = NSMenuItem(title: format?.title ?? entry.title, action: #selector(handleMenuAction(_:)), keyEquivalent: "")
        item.target = self
        let kind: FinderHandoffRequestKind = entry.isCustom ? .customMenuAction : .builtin
        // For rename in multi-select, selectedPaths is authoritative; keep parent directory normalized or omitted cleanly.
        let effectiveDir = (kind == .builtin && entry.id == "rename") ? nil : targetDirectory
        actionTag = actionTag == Int32.max ? 1 : actionTag + 1
        item.tag = actionTag
        item.representedObject = NSNumber(value: actionTag)
        pendingActions[actionTag] = MenuPayload(
            requestKind: kind,
            actionID: entry.id,
            scene: scene,
            targetDirectory: effectiveDir,
            selectedPaths: selectedPaths,
            clipboardFormat: format
        )
        return item
    }

    // No clipboard content or sample text is read by Finder. If the type list
    // isn't available, leave a plain action so the host can ask on explicit use.
    private func clipboardFormats() -> [FinderClipboardFormat] {
        let types = Set(NSPasteboard.general.types?.map(\.rawValue) ?? [])
        if types.contains(NSPasteboard.PasteboardType.fileURL.rawValue) { return [.files] }
        if [UTType.png, .jpeg, .heic, .gif, .webP, .tiff].contains(where: { types.contains($0.identifier) }) {
            return [.png, .jpg, .webp]
        }
        if types.contains(NSPasteboard.PasteboardType.string.rawValue) {
            return [.txt, .md, .json, .csv, .html, .webloc, .custom]
        }
        return []
    }

    @objc private func handleMenuAction(_ sender: NSMenuItem) {
        let key = (sender.representedObject as? NSNumber)?.intValue ?? sender.tag
        guard let payload = pendingActions.removeValue(forKey: key) else { return }

        if payload.requestKind == .builtin {
            // Handle read-only path/name clipboard actions directly inside FinderSync without waking host.
            switch payload.actionID {
            case "path":
                let paths = payload.scene == "space"
                    ? (payload.targetDirectory.map { [$0] } ?? [])
                    : (payload.selectedPaths.isEmpty ? (payload.targetDirectory.map { [$0] } ?? []) : payload.selectedPaths)
                if !paths.isEmpty {
                    copyToGeneralPasteboard(paths.joined(separator: "\n"))
                }
                return
            case "filename":
                let names = payload.selectedPaths.map { URL(fileURLWithPath: $0).lastPathComponent }
                if !names.isEmpty {
                    copyToGeneralPasteboard(names.joined(separator: "\n"))
                }
                return
            case "stem":
                let stems = payload.selectedPaths.map { path -> String in
                    let name = URL(fileURLWithPath: path).lastPathComponent
                    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return name }
                    return String(name[..<dot])
                }
                if !stems.isEmpty {
                    copyToGeneralPasteboard(stems.joined(separator: "\n"))
                }
                return
            default:
                break
            }
        }

        handoffToHostViaOneShotPasteboard(payload)
    }

    private func handoffToHostViaOneShotPasteboard(_ payload: MenuPayload) {
        switch payload.requestKind {
        case .builtin:
            guard FinderActionHandoffPayload.allowedHandoffActionIDs.contains(payload.actionID) else { return }
        case .customMenuAction:
            guard FinderActionHandoffPayload.isValidOpaqueCustomActionID(payload.actionID) else { return }
        }

        let handoffID = UUID().uuidString
        let transfer = FinderActionHandoffPayload(
            handoffID: handoffID,
            requestKind: payload.requestKind,
            actionID: payload.actionID,
            scene: payload.scene,
            targetDirectory: payload.targetDirectory,
            selectedPaths: payload.scene == "space" ? [] : payload.selectedPaths,
            clipboardFormat: payload.clipboardFormat
        )

        guard let data = try? JSONEncoder().encode(transfer) else { return }

        let pbName = NSPasteboard.Name(MacMouseIPCConstants.handoffPasteboardName(for: handoffID))
        let pb = NSPasteboard(name: pbName)
        let type = NSPasteboard.PasteboardType(MacMouseIPCConstants.handoffPayloadUTI)
        pb.clearContents()
        pb.declareTypes([type], owner: nil)
        pb.setData(data, forType: type)

        if let url = URL(string: "\(MacMouseIPCConstants.urlScheme)://finder-action?id=\(handoffID)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func loadMenuSnapshot() -> FinderSyncMenuSnapshot? {
        let pb = NSPasteboard(name: NSPasteboard.Name(MacMouseIPCConstants.menuSnapshotPasteboardName))
        let type = NSPasteboard.PasteboardType(MacMouseIPCConstants.menuSnapshotUTI)
        if let data = pb.data(forType: type),
           let decoded = try? JSONDecoder().decode(FinderSyncMenuSnapshot.self, from: data) {
            return decoded
        }
        return nil
    }

    private func copyToGeneralPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
