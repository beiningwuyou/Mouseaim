import AppKit
import ApplicationServices

/// One explicit double-click, one fresh Finder selection. No pasteboard round trip.
@MainActor
enum FinderBasketSelection {
    enum Failure: LocalizedError {
        case changed, unavailable, permission, retry

        var errorDescription: String? {
            switch self {
            case .changed: "选区已变化，请重新双击右键。"
            case .unavailable: "无法读取访达选区，可将文件拖到中转站。"
            case .permission: "请在「隐私与安全 → 自动化」允许 Mouseaim 控制访达，或直接拖入中转站。"
            case .retry: "已允许读取访达，请对选中的文件再次双击右键。"
            }
        }
    }

    static func selectedURLs(frontPID: pid_t) async throws -> [URL] {
        let started = ProcessInfo.processInfo.systemUptime
        func validate() throws {
            try Task.checkCancellation()
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            guard frontPID > 0, let front = NSWorkspace.shared.frontmostApplication,
                  front.processIdentifier == frontPID, front.bundleIdentifier == "com.apple.finder",
                  CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown) >= elapsed,
                  CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) >= elapsed
            else { throw Failure.changed }
        }

        try validate()
        let read = Task.detached(priority: .userInitiated) { () throws -> [URL]? in
            try Task.checkCancellation()
            let permission = automationStatus(pid: frontPID, prompt: false)
            try Task.checkCancellation()
            if permission == noErr, let urls = try? queryFinder(pid: frontPID) { return urls }
            try Task.checkCancellation()
            if AXIsProcessTrusted(), let urls = try AXSelection(pid: frontPID).read() { return urls }
            guard permission != noErr else { throw Failure.unavailable }
            guard permission == errAEEventWouldRequireUserConsent else { throw Failure.permission }
            return nil
        }
        let urls = try await withTaskCancellationHandler {
            try await read.value
        } onCancel: {
            read.cancel()
        }
        try validate()
        if let urls { return urls }

        // The authorization sheet can change focus or stay open while the user
        // selects different files. Discard this gesture even after approval.
        let granted = await Task.detached(priority: .userInitiated) {
            automationStatus(pid: frontPID, prompt: true) == noErr
        }.value
        try Task.checkCancellation()
        throw granted ? Failure.retry : Failure.permission
    }

    private nonisolated static func automationStatus(pid: pid_t, prompt: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        guard let address = target.aeDesc else { return OSStatus(paramErr) }
        return AEDeterminePermissionToAutomateTarget(
            address, AEEventClass(kAECoreSuite), AEEventID(kAEGetData), prompt
        )
    }

    /// Finder.sdef defines 'alst' as its alias list. This is the single event
    /// for "get selection as alias list", addressed to this Finder PID only.
    nonisolated static func selectionEvent(pid: pid_t) throws -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(.init(enumCode: OSType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(.init(typeCode: OSType(typeProperty)), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(.init(typeCode: OSType(pSelection)), forKeyword: AEKeyword(keyAEKeyData))
        record.setDescriptor(.null(), forKeyword: AEKeyword(keyAEContainer))
        guard let selection = record.coerce(toDescriptorType: DescType(typeObjectSpecifier)) else {
            throw Failure.unavailable
        }
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kAECoreSuite), eventID: AEEventID(kAEGetData),
            targetDescriptor: .init(processIdentifier: pid), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(.init(typeCode: 0x616c7374), forKeyword: AEKeyword(keyAERequestedType))
        event.setParam(selection, forKeyword: AEKeyword(keyDirectObject))
        return event
    }

    private nonisolated static func queryFinder(pid: pid_t) throws -> [URL] {
        let request = try selectionEvent(pid: pid)
        let reply = try request.sendEvent(options: [
            .waitForReply, .neverInteract, .init(rawValue: UInt(kAEDoNotPromptForUserConsent))
        ], timeout: 1.0)
        guard (reply.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value ?? 0) == 0,
              let selection = reply.paramDescriptor(forKeyword: keyDirectObject) else { throw Failure.unavailable }
        return try decode(selection)
    }

    nonisolated static func decode(_ list: NSAppleEventDescriptor) throws -> [URL] {
        guard list.descriptorType == typeAEList else { throw Failure.unavailable }
        // Never silently collect a subset if one selected object has no file URL.
        return try (0..<list.numberOfItems).map { index in
            try Task.checkCancellation()
            guard let item = list.atIndex(index + 1),
                  [typeAlias, typeFileURL, typeBookmarkData, typeFSRef].contains(item.descriptorType),
                  let url = item.fileURLValue, isLocal(url) else { throw Failure.unavailable }
            return url
        }
    }

    private nonisolated static func isLocal(_ url: URL) -> Bool {
        url.isFileURL && ["", "localhost"].contains(url.host ?? "") &&
        url.path.hasPrefix("/") && url.path != "/" && !url.path.contains("\0") && !url.pathComponents.contains("..")
    }

    /// Finder exposes URLs on selected icons or their row cells in some views.
    /// Follow the focus chain only. Never guess a file path from display text,
    /// search other windows, or fall back to the enclosing folder.
    private struct AXSelection {
        let pid: pid_t
        private let deadline = ContinuousClock.now + .milliseconds(400)

        func read() throws -> [URL]? {
            let app = AXUIElementCreateApplication(pid)
            guard let focus = element(attribute(kAXFocusedUIElementAttribute, of: app)) else { return nil }
            var node = focus
            for _ in 0..<12 {
                try Task.checkCancellation()
                guard let role = attribute(kAXRoleAttribute, of: node) as? String,
                      role != kAXWindowRole, role != kAXApplicationRole else { break }
                if [kAXOutlineRole, kAXTableRole, kAXListRole, kAXGridRole, kAXBrowserRole].contains(role) {
                    guard attribute(kAXSubroleAttribute, of: node) as? String != "AXSourceList" else { return nil }
                    guard let rows = selected(in: node) else { return nil }
                    var urls: [URL] = []
                    for row in rows {
                        guard let url = rowURL(row, depth: 0) else { return nil }
                        urls.append(url)
                    }
                    guard let after = selected(in: node), rows == after,
                          let current = element(attribute(kAXFocusedUIElementAttribute, of: app)),
                          CFEqual(current, focus) else { throw Failure.changed }
                    return urls
                }
                guard let parent = element(attribute(kAXParentAttribute, of: node)) else { break }
                node = parent
            }
            return nil
        }

        private func selected(in node: AXUIElement) -> [AXUIElement]? {
            (attribute(kAXSelectedRowsAttribute, of: node) as? [AXUIElement])
                ?? (attribute(kAXSelectedChildrenAttribute, of: node) as? [AXUIElement])
        }

        private func rowURL(_ node: AXUIElement, depth: Int) -> URL? {
            let raw = attribute(kAXURLAttribute, of: node)
            if let url = (raw as? URL) ?? (raw as? String).flatMap(URL.init(string:)), isLocal(url) { return url }
            guard depth < 3, let children = attribute(kAXChildrenAttribute, of: node) as? [AXUIElement] else {
                return nil
            }
            for child in children.prefix(12) {
                if let url = rowURL(child, depth: depth + 1) { return url }
            }
            return nil
        }

        private func element(_ value: CFTypeRef?) -> AXUIElement? {
            guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }

        private func attribute(_ name: String, of node: AXUIElement) -> CFTypeRef? {
            var owner: pid_t = 0
            var value: CFTypeRef?
            guard !Task.isCancelled, ContinuousClock.now < deadline,
                  AXUIElementGetPid(node, &owner) == .success, owner == pid,
                  AXUIElementSetMessagingTimeout(node, 0.1) == .success,
                  AXUIElementCopyAttributeValue(node, name as CFString, &value) == .success else { return nil }
            return value
        }
    }
}
