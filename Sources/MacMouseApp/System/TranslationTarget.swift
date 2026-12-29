import AppKit
import ApplicationServices
import Carbon.HIToolbox
import MacMouseCore

/// Explicit actions only (selection translation or double-click collection).
/// All geometry uses the same top-left, global points as CGEvent.location.
enum TranslationTarget: Equatable, Sendable {
    case text(String)
    case image(CGRect)
    case webImage(CGRect, WebImageLinks)
    case webSurface(WebPageSurface)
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
/// the entire contents of a field, or the general pasteboard. Only explicit
/// browser collection can request URLs, after confirming the document.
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
            for attempt in 0...1 {
                try prepare(app)
                var hit: AXUIElement?
                let status = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit)
                if status == .success, let hit {
                    if let result = try inspect(hit, at: point) { return result }
                    guard webOnly else { return .unavailable }
                } else if status != .notImplemented && !(webOnly && (status == .cannotComplete || status == .noValue)) {
                    return .unavailable
                }
                // WebKit and Chromium can expose a window shell on the first hit.
                // Retry once within the same deadline, without changing browser preferences.
                if attempt == 0 {
                    // Reading just the focused element handle lets lazy browser trees initialize.
                    if webOnly { _ = try? focused(in: app) }
                    try await Task.sleep(for: .milliseconds(110))
                }
            }
            return .unavailable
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

    private var protection: String { NSAccessibility.Attribute.containsProtectedContent.rawValue }

    private func describe(_ info: Attributes) throws -> WebImageHitTest.Node {
        guard let role = info[kAXRoleAttribute] as? String, !role.isEmpty else { throw Failure.unavailable }
        let kind = (role + (info[kAXSubroleAttribute] as? String ?? "")).lowercased()
        let protected = kind.contains("secure") || kind.contains("password") || kind.contains("protected")
            || (info[protection] != nil && info[protection] as? Bool != false)
        return .init(role: role, frame: frame(info), protected: protected)
    }

    private func children(of node: AXUIElement) throws -> [AXUIElement] {
        try prepare(node)
        var list: CFArray?
        let status = AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, 12, &list)
        guard status == .success else { return [] }
        return (list as? [AXUIElement]) ?? []
    }

    /// Treat missing/unsupported AXURL as absent metadata, never as a reason
    /// to discard a valid hit. Do not parse large inline data URIs.
    private func webURL(_ node: AXUIElement?) -> URL? {
        guard let node, (try? prepare(node)) != nil else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, kAXURLAttribute as CFString, &value) == .success,
              let raw = (value as? URL)?.absoluteString ?? (value as? String),
              !raw.isEmpty, raw.utf8.count <= 8192 else { return nil }
        return URL(string: raw, encodingInvalidCharacters: false)
    }

    /// Only a confirmed web document can supply extra image candidates. An
    /// address bar, secure field or floating browser control is never a fallback.
    private func inspect(_ start: AXUIElement, at point: CGPoint?) throws -> TranslationTarget? {
        var node = start
        var image: CGRect?
        var document: AXUIElement?
        var picture: AXUIElement?
        var pictureParent: AXUIElement?
        var ancestorLink: (node: AXUIElement, frame: CGRect)?
        var nestedLink: AXUIElement?
        var overlaid = false
        var viewport: CGRect?
        var hitBounds: CGRect?
        var roots: [AXUIElement] = []
        var textField: AXUIElement?
        var canSample = false
        let keys = [kAXRoleAttribute, kAXSubroleAttribute, protection, kAXPositionAttribute, kAXSizeAttribute]
        for depth in 0..<(webOnly ? 48 : 18) {
            let info = try attributes(keys + [kAXParentAttribute], of: node)
            let desc = try describe(info)
            guard !desc.protected else { throw Failure.blocked }
            let role = desc.role
            if role == kAXApplicationRole { break }
            if role == kAXWindowRole {
                guard let window = desc.frame, let point else { return nil }
                if !webOnly {
                    guard let image else { return nil }
                    return visibleImage(image.intersection(window), at: point)
                }
                guard let document, textField == nil, let viewport else { return nil }
                let visible = viewport.intersection(window)
                guard visible.contains(point) else { return nil }
                var card = nestedLink
                if card == nil, let ancestorLink,
                   WebImageHitTest.matchesCard(ancestorLink.frame, image: image, at: point, viewport: visible) {
                    card = ancestorLink.node
                }
                var links = WebImageLinks(document: webURL(document), overlaid: overlaid)
                if let image {
                    let area = image.intersection(visible)
                    guard area.contains(point), area.width >= 16, area.height >= 16 else { return nil }
                    links.image = webURL(picture)
                    if card == nil, let parent = pictureParent {
                        card = try? WebImageHitTest.siblingLink(in: parent, at: point, image: area, viewport: visible,
                            children: children, describe: { try describe(attributes(keys, of: $0)) })
                    }
                    links.link = webURL(card)
                    return .webImage(area, links)
                }
                guard canSample else { return nil }
                links.link = webURL(card)
                return .webSurface(WebPageSurface(viewport: visible, hit: hitBounds, links: links))
            }
            if role == kAXImageRole, document == nil, let point, image == nil, let rect = desc.frame, rect.contains(point) {
                image = rect
                if webOnly {
                    picture = node
                    pictureParent = element(info[kAXParentAttribute])
                }
            }
            if role == kAXScrollAreaRole || role == "AXWebArea" || role == "AXClipView" {
                if image != nil || webOnly {
                    guard let clip = desc.frame else { return nil }
                    viewport = viewport?.intersection(clip) ?? clip
                    image = image?.intersection(clip)
                }
            }
            if webOnly, document == nil, let point {
                if depth == 0 {
                    canSample = WebImageHitTest.container(role) || role == "AXWebArea" || role == kAXImageRole
                    hitBounds = desc.frame?.integral
                }
                if role == "AXLink", ancestorLink == nil, let frame = desc.frame, frame.contains(point) {
                    ancestorLink = (node, frame)
                }
                if role == kAXButtonRole, image == nil { overlaid = true }
                if role == kAXTextAreaRole || role == kAXTextFieldRole { textField = node }
                if WebImageHitTest.container(role), roots.count < 5, desc.frame?.contains(point) != false {
                    roots.append(node)
                    if role == "AXLink" || role == kAXButtonRole { canSample = true }
                }
                if role == "AXWebArea" {
                    document = node
                    if image == nil, textField == nil, let viewport, canSample {
                        let result = try WebImageHitTest.search(at: point, roots: roots, viewport: viewport,
                            equal: { CFEqual($0, $1) }, children: children,
                            describe: { try describe(attributes(keys, of: $0)) },
                            matchingHit: ancestorLink == nil && !overlaid ? hitBounds : nil,
                            onSurfaceLink: { nestedLink = $0 },
                            onImage: { element, parent, link, behindHit in
                                picture = element
                                pictureParent = parent
                                nestedLink = link
                                overlaid = overlaid || behindHit
                            })
                        switch result {
                        case .image(let bounds): image = bounds
                        case .protected: throw Failure.blocked
                        case .missing: break
                        }
                    }
                    if image == nil {
                        if let textField, let text = try selected(in: textField) { return .text(text) }
                        if let text = try selected(in: node) { return .text(text) }
                        if let text = try selected(in: start) { return .text(text) }
                        if !canSample || textField != nil { return nil }
                    }
                }
            } else if !webOnly, let text = try selected(in: node) { return .text(text) }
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
                guard error == .attributeUnsupported || error == .noValue || error == .notImplemented
                else { throw Failure.unavailable }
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
