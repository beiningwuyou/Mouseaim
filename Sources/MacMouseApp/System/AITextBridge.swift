import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MacMouseCore

/// Read only the selected range or a file explicitly selected in Finder.
/// Only an explicit replacement in the Codex composer can use a temporary
/// paste. Never activate a target or send Return.
@MainActor
final class AITextBridge {
    private nonisolated static let inputLimit = 64 * 1024
    private nonisolated static let outputLimit = 256 * 1024

    private enum Failure: LocalizedError {
        case unavailable, changed, readOnly, unconfirmed
        case sensitive, noText, changedClipboard, copyFailed
        case inputTooLong, outputTooLong, empty, invalidFile

        var errorDescription: String? {
            switch self {
            case .unavailable: "无法访问原选区。请复制结果，在目标位置右键选择「粘贴」。"
            case .changed: "焦点或选区已改变，未替换原文。请复制结果，在目标位置右键选择「粘贴」。"
            case .readOnly: "原应用不支持直接替换此选区。请复制结果，在目标位置右键选择「粘贴」。"
            case .unconfirmed: "原应用未确认替换。请先检查原文，避免重复操作。"
            case .sensitive: "已跳过受保护或临时的剪贴板内容。"
            case .noText: "剪贴板中没有可读取的纯文本。"
            case .changedClipboard: "剪贴板已变化，请重新读取。"
            case .copyFailed: "无法写入剪贴板，请重试。"
            case .inputTooLong: "输入超过 64 KB，请选择较短的文本。"
            case .outputTooLong: "结果超过 256 KB，请分段处理。"
            case .empty: "没有可用的文本。"
            case .invalidFile: "请一次拖入或粘贴一个本机文本文件。"
            }
        }
    }

    private struct Target {
        let app: NSRunningApplication
        let element: AXUIElement
        let range: CFRange
        let text: String
    }

    private typealias Selection = (text: String, target: Target?, bounds: NSRect?)
    private let pasteboard: NSPasteboard
    private var generation: UInt64 = 0
    private var pendingPaste: TemporaryTextPaste?
    private var target: Target?
    private(set) var selectionBounds: NSRect?

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    /// A capability hint for the panel. Revalidate everything at the actual write.
    var canReplace: Bool { target != nil }

    enum Input {
        case text(String)
        case file(AIFileInput)
    }

    var usesTemporaryPaste: Bool { Self.needsPaste(target?.app.bundleIdentifier) }

    static func needsPaste(_ bundle: String?) -> Bool { bundle == "com.openai.codex" }

    func reset() {
        pendingPaste?.restore()
        pendingPaste = nil
        generation &+= 1
        target = nil
        selectionBounds = nil
    }

    func captureSelection(from front: NSRunningApplication) -> String? {
        reset()
        guard NSWorkspace.shared.frontmostApplication?.isEqual(front) == true,
              let snapshot = try? Self.selection(in: front, top: NSScreen.screens.first?.frame.maxY) else { return nil }
        target = snapshot.target
        selectionBounds = snapshot.bounds
        return snapshot.text
    }

    /// A path in a web page, editor or chat is always literal text. Only Finder
    /// can supply a selected file, and never while editing a name or searching.
    func captureInput(for front: NSRunningApplication) async throws -> Input? {
        reset()
        let ticket = generation
        if front.bundleIdentifier == "com.apple.finder" {
            let started = ProcessInfo.processInfo.systemUptime
            let focus = try await Self.finderFocus(in: front)
            if focus == .files {
                let pid = front.processIdentifier
                let urls = try await FinderBasketSelection.selectedURLs(frontPID: pid)
                guard !urls.isEmpty else { return nil }
                let file = try await AIFileInput.read(urls)
                guard try await FinderBasketSelection.selectedURLs(frontPID: pid) == urls,
                      try await Self.finderFocus(in: front) == .files,
                      generation == ticket, !front.isTerminated, !IsSecureEventInputEnabled(),
                      NSWorkspace.shared.frontmostApplication?.isEqual(front) == true else {
                    throw FinderBasketSelection.Failure.changed
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                guard [.leftMouseDown, .keyDown].allSatisfy({
                    CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) >= elapsed
                }) else { throw FinderBasketSelection.Failure.changed }
                try Task.checkCancellation()
                return .file(file)
            }
        }
        let top = NSScreen.screens.first?.frame.maxY
        guard let snapshot = try? await Self.readSelection(in: front, top: top),
              !Task.isCancelled, ticket == generation, !front.isTerminated, !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.isEqual(front) == true else { return nil }
        target = snapshot.target
        selectionBounds = snapshot.bounds
        return .text(snapshot.text)
    }

    enum FinderFocus { case text, files }

    nonisolated static func finderFocus(role: String, subrole: String?, editable: Bool) throws -> FinderFocus {
        if editable || [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) ||
            subrole == "AXSearchField" { return .text }
        guard subrole != "AXSourceList",
              [kAXOutlineRole, kAXTableRole, kAXListRole, kAXGridRole, kAXBrowserRole].contains(role)
        else { throw FinderBasketSelection.Failure.unavailable }
        return .files
    }

    @concurrent private nonisolated static func finderFocus(in front: NSRunningApplication) async throws -> FinderFocus {
        guard let (app, element, editable) = try? checkedFocus(in: front, matching: nil) else {
            throw FinderBasketSelection.Failure.unavailable
        }
        // Finder can retain a file selection while its sidebar, toolbar or a
        // preview has focus. Require a file list on this element's own ancestry.
        var node = element
        for depth in 0..<10 {
            try Task.checkCancellation()
            guard let info = try? attributes([kAXRoleAttribute, kAXSubroleAttribute, kAXParentAttribute], of: node),
                  let role = info[kAXRoleAttribute] as? String else { break }
            let subrole = info[kAXSubroleAttribute] as? String
            if let kind = try? finderFocus(role: role, subrole: subrole, editable: depth == 0 && editable) {
                guard kind == .files || depth == 0,
                      let current = try? focusedElement(in: app), CFEqual(element, current) else {
                    throw FinderBasketSelection.Failure.changed
                }
                return kind
            }
            guard subrole != "AXSourceList", [kAXRowRole, kAXCellRole, kAXGroupRole, kAXImageRole,
                                              kAXStaticTextRole, "AXIcon"].contains(role),
                  let parent = info[kAXParentAttribute], CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            node = parent as! AXUIElement
            AXUIElementSetMessagingTimeout(node, 0.1)
        }
        throw FinderBasketSelection.Failure.unavailable
    }

    // Transfer the fresh AX handle once to the main actor, never share it across tasks.
    @concurrent private nonisolated static func readSelection(in front: NSRunningApplication, top: CGFloat?) async throws -> sending Selection {
        try selection(in: front, top: top)
    }

    func replaceSelection(with text: String) async throws {
        guard let original = target else { throw Failure.readOnly }
        let viaPaste = usesTemporaryPaste
        let ticket = generation
        defer { if generation == ticket { reset() } }
        try await commit(text, viaPaste: viaPaste) {
            guard self.generation == ticket,
                  let current = try? Self.selection(in: original.app, top: nil, matching: original).target,
                  Self.matches(current.range, current.text, original.range, original.text) else { throw Failure.changed }
        } write: {
            if viaPaste {
                guard self.pasteboard.name == .general,
                      NativeMenuAction.invoke("paste", pid: original.app.processIdentifier, validate: {
                          guard self.generation == ticket, self.pendingPaste?.isCurrent == true,
                                let current = try? Self.selection(in: original.app, top: nil, matching: original).target,
                                Self.matches(current.range, current.text, original.range, original.text) else { return false }
                          return self.pendingPaste?.isCurrent == true && !Task.isCancelled
                      }) else { throw Failure.unavailable }
            } else {
                guard AXUIElementSetAttributeValue(original.element, kAXSelectedTextAttribute as CFString,
                                                   text as CFString) == .success else { throw Failure.unconfirmed }
            }
        } confirmed: {
            try Self.confirmed(text, in: original)
        }
    }

    // The nonactivating panel can still own keyboard focus during orderOut.
    // After it releases focus, perform one edit only. An AX success code is
    // not proof that a rich text editor accepted the edit.
    func commit(_ text: String, viaPaste: Bool, checkSource: () throws -> Void,
                write: () throws -> Void, confirmed: () throws -> Bool) async throws {
        try Self.validate(text, output: true)
        let ticket = generation
        try await Task.sleep(for: .milliseconds(65))
        guard generation == ticket else { throw Failure.changed }
        try checkSource()
        var paste: TemporaryTextPaste?
        defer {
            paste?.restore()
            if pendingPaste === paste { pendingPaste = nil }
        }
        if viaPaste {
            paste = try TemporaryTextPaste(pasteboard: pasteboard, text: text)
            pendingPaste = paste
            // A pasteboard owner may have taken time to supply its representations.
            try checkSource()
            guard paste?.isCurrent == true else { throw Failure.changedClipboard }
        }
        try Task.checkCancellation()
        guard generation == ticket else { throw Failure.changed }
        try write()
        // Never retry a write, even after a timeout. Only poll for acceptance.
        for delay in [55, 95, 155, 250] {
            try await Task.sleep(for: .milliseconds(delay))
            guard generation == ticket else { throw Failure.unconfirmed }
            do {
                if try confirmed() { return }
            } catch { throw Failure.unconfirmed }
        }
        throw Failure.unconfirmed
    }

    nonisolated static func matches(_ range: CFRange, _ text: String, _ expected: CFRange, _ source: String) -> Bool {
        range.location == expected.location && range.length == expected.length && text.utf8.elementsEqual(source.utf8)
    }

    // Query only the inserted range, and only if the caret or selection
    // actually moved to its expected UTF-16 boundaries.
    nonisolated static func insertedRange(start: Int, text: String, selection: CFRange) -> CFRange? {
        let length = text.utf16.count
        guard start >= 0, length > 0, start <= Int.max - length,
              (selection.location == start + length && selection.length == 0) ||
              (selection.location == start && selection.length == length) else { return nil }
        return CFRange(location: start, length: length)
    }

    private nonisolated static func confirmed(_ text: String, in original: Target) throws -> Bool {
        let (app, element, _) = try checkedFocus(in: original.app, matching: original)
        let values = try attributes([kAXSelectedTextRangeAttribute, kAXSelectedTextRangesAttribute], of: element)
        guard let selection = singleRange(values),
              var span = insertedRange(start: original.range.location, text: text, selection: selection),
              let range = AXValueCreate(.cfRange, &span),
              !IsSecureEventInputEnabled(), NSWorkspace.shared.frontmostApplication?.isEqual(original.app) == true,
              CFEqual(try focusedElement(in: app), element) else { return false }
        var raw: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                               range, &raw)
        if status == .success, let value = raw as? String {
            return value.utf8.elementsEqual(text.utf8)
        }
        guard status != .cannotComplete, !IsSecureEventInputEnabled() else { throw Failure.unconfirmed }
        if selection.length > 0 {
            let selected = try attributes([kAXSelectedTextAttribute], of: element)[kAXSelectedTextAttribute] as? String
            return selected?.utf8.elementsEqual(text.utf8) == true
        }
        if AXUIElementCopyParameterizedAttributeValue(element, kAXAttributedStringForRangeParameterizedAttribute as CFString,
                                                      range, &raw) == .success, let value = raw as? NSAttributedString {
            return value.string.utf8.elementsEqual(text.utf8)
        }
        return false
    }

    private nonisolated static func checkedFocus(in front: NSRunningApplication, matching expected: Target?)
        throws -> (AXUIElement, AXUIElement, Bool) {
        try Task.checkCancellation()
        guard AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.isEqual(front) == true, !front.isTerminated,
              front.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !ClipboardContent.shouldIgnore(type: front.bundleIdentifier ?? "") else { throw Failure.unavailable }
        if let expected, !front.isEqual(expected.app) { throw Failure.changed }

        let app = AXUIElementCreateApplication(front.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.25)
        let element = try focusedElement(in: app)
        if let expected, !CFEqual(element, expected.element) { throw Failure.changed }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success,
              pid == front.processIdentifier else { throw Failure.unavailable }
        AXUIElementSetMessagingTimeout(element, 0.25)

        // Query protection metadata separately, before requesting any text.
        let protected = NSAccessibility.Attribute.containsProtectedContent.rawValue
        let info = try attributes([kAXRoleAttribute, kAXSubroleAttribute, protected, kAXEnabledAttribute],
                                  of: element)
        guard let role = info[kAXRoleAttribute] as? String, !role.isEmpty,
              !Self.isSensitiveRole(role) else { throw Failure.unavailable }
        if let subrole = info[kAXSubroleAttribute] {
            guard let name = subrole as? String, !Self.isSensitiveRole(name) else { throw Failure.unavailable }
        }
        if let flag = info[protected], (flag as? Bool) != false { throw Failure.unavailable }

        var writable = DarwinBoolean(false)
        let canEdit = AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString,
                                                     &writable) == .success && writable.boolValue
            && info[kAXEnabledAttribute] as? Bool != false
        try Task.checkCancellation()
        guard !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.isEqual(front) == true else { throw Failure.changed }
        return (app, element, canEdit)
    }

    private nonisolated static func selection(in front: NSRunningApplication, top: CGFloat?, matching expected: Target? = nil) throws -> Selection {
        let (app, element, canEdit) = try checkedFocus(in: front, matching: expected)
        if front.bundleIdentifier == "com.apple.finder" {
            let info = try attributes([kAXRoleAttribute, kAXSubroleAttribute], of: element)
            guard let role = info[kAXRoleAttribute] as? String,
                  try finderFocus(role: role, subrole: info[kAXSubroleAttribute] as? String, editable: canEdit) == .text
            else { throw Failure.changed }
        }
        if expected != nil && !canEdit { throw Failure.readOnly }
        let values = try attributes([kAXSelectedTextAttribute, kAXSelectedTextRangeAttribute,
                                     kAXSelectedTextRangesAttribute, kAXSelectedTextMarkerRangeAttribute], of: element)
        guard let text = Self.selectedText(in: element, from: values) else { throw Failure.noText }
        try validate(text, output: false)
        try Task.checkCancellation()
        let bounds = top.flatMap { Self.bounds(of: element, using: values, top: $0) }
        guard !IsSecureEventInputEnabled(), !front.isTerminated,
              NSWorkspace.shared.frontmostApplication?.isEqual(front) == true,
              CFEqual(try focusedElement(in: app), element) else { throw Failure.changed }
        guard canEdit, let range = Self.singleRange(values), range.length == text.utf16.count else { return (text, nil, bounds) }
        return (text, Target(app: front, element: element, range: range, text: text), bounds)
    }

    /// Ask only for the bounds of the already validated selection. Unsupported
    /// accessibility ranges simply fall back to positioning near the pointer.
    private nonisolated static func bounds(of element: AXUIElement, using values: [String: AnyObject], top: CGFloat) -> NSRect? {
        guard !IsSecureEventInputEnabled() else { return nil }
        // Geometry is optional. A slow editor can still return a usable selection.
        AXUIElementSetMessagingTimeout(element, 0.04)
        defer { AXUIElementSetMessagingTimeout(element, 0.25) }
        let ranges = [(kAXSelectedTextRangeAttribute, kAXBoundsForRangeParameterizedAttribute),
                      (kAXSelectedTextMarkerRangeAttribute, kAXBoundsForTextMarkerRangeParameterizedAttribute)]
        for (attribute, parameter) in ranges {
            guard let range = values[attribute] else { continue }
            var value: CFTypeRef?
            var rect = CGRect.zero
            guard AXUIElementCopyParameterizedAttributeValue(element, parameter as CFString, range, &value) == .success,
                  let value, CFGetTypeID(value) == AXValueGetTypeID(),
                  AXValueGetValue(value as! AXValue, .cgRect, &rect),
                  !rect.isEmpty, rect.minX.isFinite, rect.maxX.isFinite, rect.minY.isFinite, rect.maxY.isFinite
            else { continue }
            return NSRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
        }
        return nil
    }

    /// Web editors may expose just a range or marker. Resolve only that range;
    /// never request the field's value, switch focus or simulate a Copy command.
    private nonisolated static func selectedText(in element: AXUIElement, from values: [String: AnyObject]) -> String? {
        if let direct = values[kAXSelectedTextAttribute] as? String, !direct.isEmpty { return direct }
        func resolve(_ range: AnyObject, with attribute: String) -> String? {
            var value: CFTypeRef?
            guard !IsSecureEventInputEnabled(),
                  AXUIElementCopyParameterizedAttributeValue(element, attribute as CFString, range, &value) == .success,
                  let text = value as? String, !text.isEmpty else { return nil }
            return text
        }
        if let raw = values[kAXSelectedTextRangeAttribute], CFGetTypeID(raw) == AXValueGetTypeID() {
            var range = CFRange()
            if AXValueGetValue(raw as! AXValue, .cfRange, &range), range.location >= 0, range.length > 0,
               range.length <= inputLimit, let text = resolve(raw, with: kAXStringForRangeParameterizedAttribute),
               text.utf16.count == range.length { return text }
        }
        if let range = values[kAXSelectedTextMarkerRangeAttribute],
           CFGetTypeID(range) == AXTextMarkerRangeGetTypeID() {
            return resolve(range, with: kAXStringForTextMarkerRangeParameterizedAttribute)
        }
        return nil
    }

    nonisolated static func isSensitiveRole(_ value: String) -> Bool {
        let role = value.lowercased()
        return role.contains("secure") || role.contains("password") || role.contains("protected")
    }

    nonisolated static func focusedElement(in application: AXUIElement) throws -> AXUIElement {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { throw Failure.unavailable }
        return value as! AXUIElement
    }

    /// Request related attributes together so separately changing text and range
    /// aren't read in different IPC calls. Unsupported optional attributes are OK.
    nonisolated static func attributes(_ names: [String], of element: AXUIElement) throws -> [String: AnyObject] {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &raw) == .success,
              let values = raw as? [AnyObject], values.count == names.count else { throw Failure.unavailable }
        var result: [String: AnyObject] = [:]
        for (name, value) in zip(names, values) {
            if value is NSNull { continue }
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError {
                var error = AXError.success
                guard AXValueGetValue(value as! AXValue, .axError, &error),
                      error == .attributeUnsupported || error == .noValue else { throw Failure.unavailable }
                continue
            }
            result[name] = value
        }
        return result
    }

    nonisolated static func singleRange(_ values: [String: AnyObject]) -> CFRange? {
        func decode(_ value: AnyObject?) -> CFRange? {
            var range = CFRange()
            guard let value, CFGetTypeID(value) == AXValueGetTypeID(),
                  AXValueGetType(value as! AXValue) == .cfRange,
                  AXValueGetValue(value as! AXValue, .cfRange, &range),
                  range.location >= 0, range.length >= 0,
                  range.location <= Int.max - range.length else { return nil }
            return range
        }
        guard let range = decode(values[kAXSelectedTextRangeAttribute]) else { return nil }
        if let multiple = values[kAXSelectedTextRangesAttribute] {
            guard let ranges = multiple as? [AnyObject] else { return nil }
            if ranges.isEmpty, range.length == 0 { return range }
            guard ranges.count == 1,
                  let only = decode(ranges.first), only.location == range.location, only.length == range.length else { return nil }
        }
        return range
    }

    // Capture the file representation during the drop/paste event. A string
    // representation alone never gives the panel permission to open a file.
    static func fileURLs(from board: NSPasteboard) throws -> [URL] {
        let stamp = board.changeCount
        guard let items = board.pasteboardItems, items.count == 1, let item = items.first,
              item.types.contains(.fileURL) else { throw Failure.invalidFile }
        guard !item.types.contains(where: { ClipboardContent.shouldIgnore(type: $0.rawValue) })
        else { throw Failure.sensitive }
        guard let value = item.string(forType: .fileURL), let url = URL(string: value),
              url.isFileURL else { throw Failure.invalidFile }
        guard board.changeCount == stamp else { throw Failure.changedClipboard }
        return [url]
    }

    var clipboardFileBoard: NSPasteboard? {
        pasteboard.types?.contains(.fileURL) == true ? pasteboard : nil
    }

    func readClipboardText() throws -> String {
        let stamp = pasteboard.changeCount
        guard let items = pasteboard.pasteboardItems, !items.isEmpty, items.count <= 64 else {
            throw Failure.noText
        }
        // Inspect all declarations before asking any provider to render data.
        guard !items.contains(where: { item in
            item.types.contains { ClipboardContent.shouldIgnore(type: $0.rawValue) }
        }) else { throw Failure.sensitive }
        var text = ""
        for item in items {
            guard !item.types.contains(.fileURL), let value = item.string(forType: .string) else {
                throw Failure.noText
            }
            if !text.isEmpty { text += "\n" }
            guard value.utf8.count <= Self.inputLimit - text.utf8.count else { throw Failure.inputTooLong }
            text += value
        }
        guard pasteboard.changeCount == stamp else { throw Failure.changedClipboard }
        try Self.validate(text, output: false)
        // Switching to another source invalidates the previous editor selection.
        reset()
        return text
    }

    var clipboardChangeCount: Int { pasteboard.changeCount }

    func copyResult(_ text: String) throws {
        try Self.validate(text, output: true)
        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string) else { throw Failure.copyFailed }
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else { throw Failure.copyFailed }
    }

    private nonisolated static func validate(_ text: String, output: Bool) throws {
        guard text.utf8.count <= (output ? Self.outputLimit : Self.inputLimit) else {
            throw output ? Failure.outputTooLong : Failure.inputTooLong
        }
        guard !text.utf8.contains(0), text.contains(where: { !$0.isWhitespace }) else { throw Failure.empty }
    }
}
