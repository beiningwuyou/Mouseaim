import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MacMouseCore

/// User-initiated text transfers only. Never fetch the full field value,
/// simulate keystrokes, change focus or fall back to a pasteboard round trip.
@MainActor
final class AITextBridge {
    private nonisolated static let inputLimit = 64 * 1024
    private nonisolated static let outputLimit = 256 * 1024

    private enum Failure: LocalizedError {
        case unavailable, changed, readOnly, unconfirmed
        case sensitive, noText, changedClipboard, copyFailed
        case inputTooLong, outputTooLong, empty

        var errorDescription: String? {
            switch self {
            case .unavailable: "无法访问原选区。请复制结果后手动粘贴。"
            case .changed: "焦点或选区已改变，未替换原文。请复制结果后手动粘贴。"
            case .readOnly: "原应用不支持直接替换此选区。请复制结果后手动粘贴。"
            case .unconfirmed: "原应用未确认替换。请先检查原文，避免重复操作。"
            case .sensitive: "已跳过受保护或临时的剪贴板内容。"
            case .noText: "剪贴板中没有可读取的纯文本。"
            case .changedClipboard: "剪贴板已变化，请重新读取。"
            case .copyFailed: "无法写入剪贴板，请重试。"
            case .inputTooLong: "输入超过 64 KB，请选择较短的文本。"
            case .outputTooLong: "结果超过 256 KB，请分段处理。"
            case .empty: "没有可用的文本。"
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
    private var target: Target?
    private(set) var selectionBounds: NSRect?

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    /// A capability hint for the panel. Revalidate everything at the actual write.
    var canReplace: Bool { target != nil }

    func reset() {
        generation &+= 1
        target = nil
        selectionBounds = nil
    }

    func captureSelection() -> String? {
        reset()
        guard let front = NSWorkspace.shared.frontmostApplication,
              let snapshot = try? Self.selection(in: front, top: NSScreen.screens.first?.frame.maxY) else { return nil }
        target = snapshot.target
        selectionBounds = snapshot.bounds
        return snapshot.text
    }

    /// Called only after an explicit action, while the source editor still has focus.
    func captureSelection(for front: NSRunningApplication) async -> String? {
        reset()
        let ticket = generation
        let top = NSScreen.screens.first?.frame.maxY
        guard let snapshot = try? await Self.readSelection(in: front, top: top),
              !Task.isCancelled, ticket == generation, !front.isTerminated, !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.isEqual(front) == true else { return nil }
        target = snapshot.target
        selectionBounds = snapshot.bounds
        return snapshot.text
    }

    // Transfer the fresh AX handle once to the main actor, never share it across tasks.
    @concurrent private nonisolated static func readSelection(in front: NSRunningApplication, top: CGFloat?) async throws -> sending Selection {
        try selection(in: front, top: top)
    }

    func replaceSelection(with text: String) throws {
        try Self.validate(text, output: true)
        guard let original = target else { throw Failure.readOnly }
        defer { reset() }
        guard let current = try Self.selection(in: original.app, top: nil, matching: original).target else { throw Failure.readOnly }
        // Swift String equality treats canonically equivalent strings as equal.
        // For an edit, both the UTF-16 range and the actual contents must match.
        guard current.range.location == original.range.location,
              current.range.length == original.range.length,
              current.text.utf8.elementsEqual(original.text.utf8) else { throw Failure.changed }

        // A timeout can mean the other app performed the edit but didn't reply.
        // Do not retry, rewrite AXValue, or alter the clipboard on failure.
        guard AXUIElementSetAttributeValue(current.element, kAXSelectedTextAttribute as CFString,
                                           text as CFString) == .success else { throw Failure.unconfirmed }
    }

    private nonisolated static func selection(in front: NSRunningApplication, top: CGFloat?, matching expected: Target? = nil) throws -> Selection {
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
        if expected != nil && !canEdit { throw Failure.readOnly }
        try Task.checkCancellation()
        guard !IsSecureEventInputEnabled(),
              NSWorkspace.shared.frontmostApplication?.isEqual(front) == true else { throw Failure.changed }
        let values = try attributes([kAXSelectedTextAttribute, kAXSelectedTextRangeAttribute,
                                     kAXSelectedTextRangesAttribute, kAXSelectedTextMarkerRangeAttribute], of: element)
        guard let text = Self.selectedText(in: element, from: values) else { throw Failure.noText }
        try validate(text, output: false)
        try Task.checkCancellation()
        let bounds = top.flatMap { Self.bounds(of: element, using: values, top: $0) }
        guard !IsSecureEventInputEnabled(), !front.isTerminated,
              NSWorkspace.shared.frontmostApplication?.isEqual(front) == true,
              CFEqual(try focusedElement(in: app), element) else { throw Failure.changed }
        guard canEdit, let range = Self.singleRange(values, text: text) else { return (text, nil, bounds) }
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

    private nonisolated static func isSensitiveRole(_ value: String) -> Bool {
        let role = value.lowercased()
        return role.contains("secure") || role.contains("password") || role.contains("protected")
    }

    private nonisolated static func focusedElement(in application: AXUIElement) throws -> AXUIElement {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { throw Failure.unavailable }
        return value as! AXUIElement
    }

    /// Request related attributes together so separately changing text and range
    /// aren't read in different IPC calls. Unsupported optional attributes are OK.
    private nonisolated static func attributes(_ names: [String], of element: AXUIElement) throws -> [String: AnyObject] {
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

    private nonisolated static func singleRange(_ values: [String: AnyObject], text: String) -> CFRange? {
        func decode(_ value: AnyObject?) -> CFRange? {
            var range = CFRange()
            guard let value, CFGetTypeID(value) == AXValueGetTypeID(),
                  AXValueGetType(value as! AXValue) == .cfRange,
                  AXValueGetValue(value as! AXValue, .cfRange, &range),
                  range.location >= 0, range.length > 0, range.length == text.utf16.count,
                  range.location <= Int.max - range.length else { return nil }
            return range
        }
        guard let range = decode(values[kAXSelectedTextRangeAttribute]) else { return nil }
        if let multiple = values[kAXSelectedTextRangesAttribute] {
            guard let ranges = multiple as? [AnyObject], ranges.count == 1,
                  let only = decode(ranges.first), only.location == range.location else { return nil }
        }
        return range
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
