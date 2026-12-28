import AppKit
@preconcurrency import ApplicationServices
import MacMouseCore

/// Resolve an action again in the active window, never by a saved coordinate or by
/// matching web page content. Accessibility IPC runs outside of the event tap.
enum BrowserToolbar {
    private struct Button {
        let id: String
        let element: AXUIElement
    }

    static func scan(pid: pid_t) async -> [BrowserTool] {
        await Task.detached(priority: .userInitiated) {
            var seen = Set<String>()
            return buttons(pid: pid).compactMap { seen.insert($0.id).inserted ? BrowserTool(id: $0.id) : nil }
        }.value
    }

    static func press(_ id: String, pid: pid_t) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            let app = AXUIElementCreateApplication(pid)
            guard let window = focusedWindow(app) else { return false }
            var matches = buttons(pid: pid).filter { $0.id == id }.map(\.element)
            if matches.isEmpty, id == "translatePage", let bar = element(app, kAXMenuBarAttribute) {
                for item in children(bar) where ["显示", "查看", "View", "页面", "Page"].contains(string(item, kAXTitleAttribute)) {
                    matches = children(item).flatMap(children).filter { isTranslation(string($0, kAXTitleAttribute)) }
                    if !matches.isEmpty { break }
                }
            }
            guard matches.count == 1, let target = matches.first,
                  let current = focusedWindow(app), CFEqual(current, window),
                  (value(app, kAXFrontmostAttribute) as? Bool) == true,
                  (value(target, kAXEnabledAttribute) as? Bool) != false else { return false }
            return AXUIElementPerformAction(target, kAXPressAction as CFString) == .success
        }.value
    }

    static func isTranslation(_ title: String) -> Bool {
        ["翻译", "翻译网页", "翻译此页", "翻译此网页", "Translate", "Translate Page", "Translate this page"]
            .contains(title.trimmingCharacters(in: CharacterSet(charactersIn: ".… ")))
            || ["翻译成", "翻译为", "Translate to ", "Translate Page to "].contains { title.hasPrefix($0) }
    }

    static func actionID(name: String, inExtensions: Bool) -> String? {
        guard let first = name.split(whereSeparator: \.isNewline).first else { return nil }
        let label = first.trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty, label.count <= 96, !label.contains("://") else { return nil }
        if ["Extensions", "扩展程序", "扩展", "擴充功能", "附加组件", "管理扩展"].contains(label) {
            return "browserExtensions"
        }
        if !inExtensions, isTranslation(label) { return "translatePage" }
        let known = ["Notion Web Clipper", "Save to Notion", "Obsidian Web Clipper", "简存", "沉浸式翻译",
                     "Immersive Translate", "Raindrop.io", "Cubox", "Readwise", "Web Clipper", "剪藏"]
        guard inExtensions || known.contains(where: { label.localizedCaseInsensitiveContains($0) })
                || ["有权访问此网站", "可以读取和更改", "Has access to this site", "Wants access to this site"]
                    .contains(where: { name.localizedCaseInsensitiveContains($0) }) else { return nil }
        return BrowserTool(label).id
    }

    private static func buttons(pid: pid_t) -> [Button] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let window = focusedWindow(app) else { return [] }
        var stack = [(window, false, false, 0)]
        var result: [Button] = []
        let until = ProcessInfo.processInfo.systemUptime + 0.6
        var budget = 280
        while let (node, toolbar, extensions, depth) = stack.popLast(), budget > 0,
              ProcessInfo.processInfo.systemUptime < until {
            budget -= 1
            let role = string(node, kAXRoleAttribute)
            // Skip web areas, tab titles, bookmarks, popovers and text fields.
            guard ["AXWindow", "AXGroup", "AXToolbar", "AXSplitGroup", "AXButton", "AXMenuButton",
                   "AXPopUpButton", "AXCheckBox"].contains(role) else { continue }
            let inBar = toolbar || role == "AXToolbar"
            if role == "AXButton" || role == "AXMenuButton" || role == "AXPopUpButton" || role == "AXCheckBox" {
                guard inBar || extensions else { continue }
                let labels = [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute].map { string(node, $0) }
                if let id = labels.lazy.compactMap({ actionID(name: $0, inExtensions: extensions) }).first {
                    result.append(Button(id: id, element: node))
                }
                continue
            }
            guard depth < 12 else { continue }
            let group = string(node, kAXDescriptionAttribute) + " " + string(node, kAXTitleAttribute)
            if group.contains("书签") || group.localizedCaseInsensitiveContains("Bookmarks") { continue }
            let inGroup = extensions || group.contains("扩展") || group.localizedCaseInsensitiveContains("Extensions")
            for child in children(node).reversed() { stack.append((child, inBar, inGroup, depth + 1)) }
        }
        return result
    }

    private static func value(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, key as CFString, &result) == .success else { return nil }
        return result
    }

    private static func string(_ node: AXUIElement, _ key: String) -> String {
        value(node, key) as? String ?? ""
    }

    private static func children(_ node: AXUIElement) -> [AXUIElement] {
        value(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func element(_ node: AXUIElement, _ key: String) -> AXUIElement? {
        guard let object = value(node, key), CFGetTypeID(object) == AXUIElementGetTypeID() else { return nil }
        return (object as! AXUIElement)
    }

    private static func focusedWindow(_ app: AXUIElement) -> AXUIElement? {
        element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute)
    }
}
