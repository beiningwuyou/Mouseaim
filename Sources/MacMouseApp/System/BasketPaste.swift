import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MacMouseCore

/// An invocation from a wheel uses its original screen point, never the
/// position of a subsequent click on the palette. Do not activate another app.
@MainActor
enum BasketPaste {
    static let manualPaste = "已复制。请在目标输入框中右键选择「粘贴」。"

    struct Target {
        fileprivate let app: NSRunningApplication
        fileprivate let application: AXUIElement
        fileprivate let field: AXUIElement
        fileprivate let previousFocus: Focus
        fileprivate let point: CGPoint?
    }

    /// No focused control is normal in a new window. An AX communication
    /// error, in contrast, must abort the operation.
    fileprivate enum Focus: Equatable {
        case none
        case element(AXUIElement)

        init?(_ application: AXUIElement) {
            var raw: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(application, kAXFocusedUIElementAttribute as CFString, &raw)
            if result == .noValue { self = .none; return }
            guard result == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            self = .element(raw as! AXUIElement)
        }
    }

    static func sendToFrontApplication(plainText: Bool, at point: CGPoint? = nil, pid: pid_t? = nil) -> Bool {
        let board = NSPasteboard.general
        let stamp = board.changeCount
        guard let target = capture(at: point, pid: pid) else { return false }
        // A direct pointer action has no basket metadata. Inspect advertised
        // types only. File URLs may also advertise a plain-text file name.
        var text = plainText
        if point != nil {
            guard let types = board.types, !types.isEmpty,
                  !types.contains(where: { ClipboardContent.shouldIgnore(type: $0.rawValue) }) else { return false }
            text = declaresText(types)
        }
        return paste(into: target, stamp: stamp, plainText: text)
    }

    static func declaresText(_ types: [NSPasteboard.PasteboardType]) -> Bool {
        types.contains(.string) && !types.contains(.fileURL)
    }

    /// Capture before a nonactivating panel borrows focus. If the pointer
    /// missed an input, never fall back to a different focused editor.
    static func capture(at point: CGPoint?, pid: pid_t? = nil) -> Target? {
        guard let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated,
              pid == nil || pid == app.processIdentifier, !IsSecureEventInputEnabled(),
              acceptsTarget(pid: app.processIdentifier, bundle: app.bundleIdentifier, plainText: true),
              EventTapController.access() == .global else { return nil }
        let application = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.15)
        guard let focus = Focus(application) else { return nil }
        let field: AXUIElement
        if let point {
            guard let hit = input(at: point, pid: app.processIdentifier) else { return nil }
            field = hit
        } else {
            guard case let .element(element) = focus,
                  isInput(element, pid: app.processIdentifier) == true else { return nil }
            field = element
        }
        return Target(app: app, application: application, field: field, previousFocus: focus, point: point)
    }

    /// Return focus to the original field before asking its application to paste.
    /// The delayed work is canceled when the palette is opened again or shut down.
    static func afterDismissal(into target: Target?, pasteboard: NSPasteboard, stamp: Int,
                               plainText: Bool, feedback: ((String) -> Void)?) -> Task<Void, Never>? {
        guard let target, pasteboard.name == .general else {
            feedback?(manualPaste)
            return nil
        }
        return Task {
            do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
            guard !Task.isCancelled else { return }
            if !paste(into: target, stamp: stamp, plainText: plainText) {
                feedback?(pasteboard.changeCount == stamp ? manualPaste : "剪贴板已变化，已取消粘贴。")
            }
        }
    }

    private static func paste(into target: Target, stamp: Int, plainText: Bool) -> Bool {
        let pid = target.app.processIdentifier
        func valid() -> Bool {
            !Task.isCancelled && !target.app.isTerminated && !IsSecureEventInputEnabled()
                && NSWorkspace.shared.frontmostApplication?.isEqual(target.app) == true
                && NSPasteboard.general.changeCount == stamp
        }
        guard valid(), acceptsTarget(pid: pid, bundle: target.app.bundleIdentifier, plainText: plainText),
              Focus(target.application) == target.previousFocus else { return false }
        if let point = target.point {
            // Recheck the exact field in its original application. A closing
            // Mouseaim palette can still briefly cover the pointer location.
            guard let hit = input(at: point, pid: pid, within: target.application),
                  CFEqual(hit, target.field) else { return false }
            let wasFocused = target.previousFocus == .element(hit)
            if !wasFocused {
                guard valid(), AXUIElementSetAttributeValue(hit, kAXFocusedAttribute as CFString,
                                                            kCFBooleanTrue) == .success else { return false }
            }
            guard Focus(target.application) == .element(hit), valid(),
                  positionCaret(in: hit, at: point, wasFocused: wasFocused) else { return false }
        }
        return NativeMenuAction.invoke("paste", pid: pid, validate: {
            guard valid(), isInput(target.field, pid: pid) == true,
                  let focused = try? AITextBridge.focusedElement(in: target.application),
                  CFEqual(target.field, focused) else { return false }
            return valid()
        })
    }

    enum Caret: Equatable { case preserve, insert(Int), unavailable }

    static func caret(wasFocused: Bool, selection: CFRange?, hit: Int?, count: Int?) -> Caret {
        // Preserve a deliberate selection, including one the app can't expose.
        // A newly focused field may have selected its whole value automatically.
        if wasFocused && selection?.length != 0 { return .preserve }
        if count == 0 { return .preserve }
        if let hit, hit >= 0, hit <= (count ?? Int.max) { return .insert(hit) }
        return wasFocused ? .preserve : .unavailable
    }

    private static func positionCaret(in field: AXUIElement, at point: CGPoint, wasFocused: Bool) -> Bool {
        let keys = [kAXSelectedTextRangeAttribute, kAXSelectedTextRangesAttribute, kAXNumberOfCharactersAttribute]
        guard let info = try? AITextBridge.attributes(keys, of: field) else { return false }
        let selection = AITextBridge.singleRange(info)
        var hit: Int?
        var p = point
        var range = CFRange()
        var value: CFTypeRef?
        if let position = AXValueCreate(.cgPoint, &p),
           AXUIElementCopyParameterizedAttributeValue(field, kAXRangeForPositionParameterizedAttribute as CFString,
                                                       position, &value) == .success,
           let value, CFGetTypeID(value) == AXValueGetTypeID(),
           AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0 {
            hit = range.location
        }
        switch caret(wasFocused: wasFocused, selection: selection, hit: hit,
                     count: info[kAXNumberOfCharactersAttribute] as? Int) {
        case .preserve: return true
        case .unavailable: return false
        case .insert(let location):
            if selection?.length == 0 && selection?.location == location { return true }
            var insertion = CFRange(location: location, length: 0)
            guard let value = AXValueCreate(.cfRange, &insertion),
                  AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value) == .success,
                  let confirmed = try? AITextBridge.attributes(keys, of: field),
                  let current = AITextBridge.singleRange(confirmed) else { return false }
            return current.length == 0 && current.location == location
        }
    }

    private static func input(at point: CGPoint, pid: pid_t, within application: AXUIElement? = nil) -> AXUIElement? {
        let system = application ?? AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.15)
        var hit: AXUIElement?
        guard point.x.isFinite, point.y.isFinite,
              AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit) == .success,
              var element = hit else { return nil }
        // Web editors often expose a static text child at the clicked glyph.
        for _ in 0..<7 {
            guard let editable = isInput(element, pid: pid) else { return nil }
            if editable { return element }
            var parent: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parent) == .success,
                  let parent, CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = parent as! AXUIElement
        }
        return nil
    }

    /// nil stops the walk: never cross a secure control into a writable parent.
    private static func isInput(_ element: AXUIElement, pid: pid_t) -> Bool? {
        var owner: pid_t = 0
        AXUIElementSetMessagingTimeout(element, 0.12)
        let protected = NSAccessibility.Attribute.containsProtectedContent.rawValue
        guard AXUIElementGetPid(element, &owner) == .success, owner == pid,
              let info = try? AITextBridge.attributes([kAXRoleAttribute, kAXSubroleAttribute, kAXEnabledAttribute,
                                                       protected, "AXEditable"], of: element),
              let role = info[kAXRoleAttribute] as? String else { return nil }
        return permitsInput(role: role, subrole: info[kAXSubroleAttribute] as? String,
                            enabled: info[kAXEnabledAttribute] as? Bool, editable: info["AXEditable"] as? Bool,
                            protected: info[protected] != nil && (info[protected] as? Bool) != false)
    }

    static func permitsInput(role: String, subrole: String?, enabled: Bool?,
                             editable: Bool?, protected: Bool) -> Bool? {
        guard enabled != false, !protected, !AITextBridge.isSensitiveRole(role),
              !AITextBridge.isSensitiveRole(subrole ?? ""), !role.isEmpty else { return nil }
        if editable == true { return true }
        if [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) || subrole == "AXSearchField" {
            return editable == false ? nil : true
        }
        return [kAXStaticTextRole, kAXGroupRole, "AXLink"].contains(role) ? false : nil
    }

    static func acceptsTarget(pid: pid_t, bundle: String?, plainText: Bool = false) -> Bool {
        guard let bundle, pid > 0, pid != getpid(), bundle != "local.macmouse.app",
              !ClipboardContent.shouldIgnore(type: bundle) else { return false }
        // Do not duplicate collected files into their source or import them into Photos.
        switch BasketRightClick.Source(app: bundle) {
        case .browser: return plainText
        case .none: return true
        default: return false
        }
    }
}
