import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MacMouseCore

/// Explicit actions only (selection translation or double-click collection).
/// All geometry uses the same top-left, global points as CGEvent.location.
enum TranslationTarget: Sendable {
    case text(String)
    case image(CGRect)
    case unavailable
    case protected

    static func resolve(at point: CGPoint, frontPID: pid_t, webOnly: Bool = false) async -> TranslationTarget {
        guard !Task.isCancelled, frontPID > 0, frontPID != getpid(),
              point.x.isFinite, point.y.isFinite, AXIsProcessTrusted(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == frontPID else { return .unavailable }
        guard !IsSecureEventInputEnabled(),
              !ClipboardContent.shouldIgnore(type: NSRunningApplication(processIdentifier: frontPID)?.bundleIdentifier ?? "")
        else { return .protected }

        let query = Task.detached(priority: .userInitiated) {
            await SelectionQuery(pid: frontPID, webOnly: webOnly).lookup(at: point)
        }
        let result = await withTaskCancellationHandler {
            await query.value
        } onCancel: {
            query.cancel()
        }
        guard !Task.isCancelled,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == frontPID else { return .unavailable }
        return IsSecureEventInputEnabled() ? .protected : result
    }
}

/// The app itself is the root of the hit test. Never read another process,
/// the entire contents of a field, an image URL, or the general pasteboard.
private struct SelectionQuery {
    let pid: pid_t
    let webOnly: Bool
    private let deadline = ContinuousClock.now + .milliseconds(900)
    private enum Failure: Error { case blocked, unavailable }
    private typealias Attributes = [String: AnyObject]

    func lookup(at point: CGPoint) async -> TranslationTarget {
        let app = AXUIElementCreateApplication(pid)
        do {
            // Browser collection is bound to the hit-tested document. The
            // focused element can instead be an address field or another tab.
            if !webOnly, let focus = try focused(in: app), let text = try inspect(focus, at: nil) {
                guard let current = try focused(in: app), CFEqual(current, focus) else { return .unavailable }
                return text
            }
            try prepare(app)
            var hit: AXUIElement?
            var status = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
            // The first hit can activate WebKit's accessibility tree lazily.
            if status == .notImplemented {
                try await Task.sleep(for: .milliseconds(120))
                try prepare(app)
                status = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
            }
            guard status == .success, let hit else { return .unavailable }
            return try inspect(hit, at: point) ?? .unavailable
        } catch Failure.blocked {
            return .protected
        } catch {
            return .unavailable
        }
    }

    private func prepare(_ element: AXUIElement) throws {
        var owner: pid_t = 0
        guard !Task.isCancelled, ContinuousClock.now < deadline,
              AXUIElementGetPid(element, &owner) == .success, owner == pid,
              AXUIElementSetMessagingTimeout(element, 0.15) == .success else { throw Failure.unavailable }
        guard !IsSecureEventInputEnabled() else { throw Failure.blocked }
    }

    private func focused(in app: AXUIElement) throws -> AXUIElement? {
        try prepare(app)
        var raw: CFTypeRef?
        switch AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &raw) {
        case .success: return element(raw)
        case .attributeUnsupported, .noValue, .notImplemented: return nil
        default: throw Failure.unavailable
        }
    }

    /// Follow only the focused and hit-tested ancestor chains. Browsers may
    /// expose a selection on the enclosing web area instead of a text leaf.
    private func inspect(_ start: AXUIElement, at point: CGPoint?) throws -> TranslationTarget? {
        var node = start
        var image: CGRect?
        var insidePage = false
        var textField: AXUIElement?
        for _ in 0..<(webOnly ? 48 : 18) {
            let protection = NSAccessibility.Attribute.containsProtectedContent.rawValue
            let info = try attributes([kAXRoleAttribute, kAXSubroleAttribute, protection, kAXParentAttribute,
                                       kAXPositionAttribute, kAXSizeAttribute], of: node)
            guard let role = info[kAXRoleAttribute] as? String, !role.isEmpty else { return nil }
            let subrole = info[kAXSubroleAttribute] as? String ?? ""
            let kind = (role + subrole).lowercased()
            guard !(kind.contains("secure") || kind.contains("password") || kind.contains("protected")),
                  info[protection] == nil || info[protection] as? Bool == false else { throw Failure.blocked }
            if role == kAXApplicationRole { break }
            if role == kAXWindowRole {
                guard !webOnly || insidePage, let image, let frame = frame(info) else { return nil }
                return visibleImage(image.intersection(frame), at: point)
            }
            if role == kAXImageRole, point != nil, image == nil {
                image = frame(info)
            } else if image != nil, role == kAXScrollAreaRole || role == "AXWebArea" || role == "AXClipView" {
                guard let viewport = frame(info) else { return nil }
                image = image?.intersection(viewport)
            }
            if webOnly {
                if role == kAXTextAreaRole || role == kAXTextFieldRole { textField = node }
                if role == "AXWebArea" {
                    insidePage = true
                    // Read the selection only after confirming a web document.
                    // A hovered image takes precedence over stale selected text.
                    if image == nil {
                        if let textField, let text = try selected(in: textField) { return .text(text) }
                        if let text = try selected(in: node) { return .text(text) }
                        if let text = try selected(in: start) { return .text(text) }
                        return nil
                    }
                }
            } else if let text = try selected(in: node) { return .text(text) }
            guard let next = element(info[kAXParentAttribute]), !CFEqual(next, node) else { break }
            node = next
        }
        return nil
    }

    private func visibleImage(_ frame: CGRect, at point: CGPoint?) -> TranslationTarget? {
        guard let point, frame.contains(point), frame.width >= 16, frame.height >= 16 else { return nil }
        return .image(frame)
    }

    private func selected(in node: AXUIElement) throws -> String? {
        let selection = try attributes([kAXSelectedTextAttribute, kAXSelectedTextRangeAttribute,
                                        kAXSelectedTextMarkerRangeAttribute], of: node)
        var result = selection[kAXSelectedTextAttribute] as? String
        if result?.isEmpty != false, let range = selection[kAXSelectedTextRangeAttribute] {
            var span = CFRange()
            if decode(range, .cfRange, into: &span), span.location >= 0, span.length > 0, span.length <= 65_536 {
                result = try string(in: node, for: range, using: kAXStringForRangeParameterizedAttribute)
            }
        }
        if result?.isEmpty != false, let marker = selection[kAXSelectedTextMarkerRangeAttribute],
           CFGetTypeID(marker) == AXTextMarkerRangeGetTypeID() {
            result = try string(in: node, for: marker, using: kAXStringForTextMarkerRangeParameterizedAttribute)
        }
        guard let result else { return nil }
        guard result.utf8.count <= 65_536, !result.utf8.contains(0) else { throw Failure.unavailable }
        let value = result.replacingOccurrences(of: "\u{fffc}", with: "")
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : (webOnly ? value : clean)
    }

    private func string(in node: AXUIElement, for range: AnyObject, using key: String) throws -> String? {
        try prepare(node)
        var raw: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(node, key as CFString, range, &raw) == .success else { return nil }
        return raw as? String
    }

    private func attributes(_ names: [String], of node: AXUIElement) throws -> Attributes {
        try prepare(node)
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(node, names as CFArray, [], &raw) == .success,
              let items = raw as? [AnyObject], items.count == names.count else { throw Failure.unavailable }
        var result = Attributes()
        for (key, item) in zip(names, items) {
            if item is NSNull { continue }
            var error = AXError.success
            if decode(item, .axError, into: &error) {
                guard error == .attributeUnsupported || error == .noValue else { throw Failure.unavailable }
            } else {
                result[key] = item
            }
        }
        return result
    }

    private func frame(_ values: Attributes) -> CGRect? {
        var p = CGPoint.zero
        var size = CGSize.zero
        guard decode(values[kAXPositionAttribute], .cgPoint, into: &p),
              decode(values[kAXSizeAttribute], .cgSize, into: &size),
              p.x.isFinite, p.y.isFinite, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: p, size: size)
    }

    private func decode(_ item: AnyObject?, _ type: AXValueType, into output: UnsafeMutableRawPointer) -> Bool {
        guard let item, CFGetTypeID(item) == AXValueGetTypeID() else { return false }
        return AXValueGetValue(item as! AXValue, type, output)
    }

    private func element(_ item: AnyObject?) -> AXUIElement? {
        guard let item, CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
        return (item as! AXUIElement)
    }
}
