import Foundation

public enum BrowserFamily: String, Codable, Sendable, CaseIterable {
    case chrome, safari, edge, arc, brave, firefox, vivaldi, chromium, other

    public static func match(_ bundleID: String?) -> Self? {
        switch bundleID?.lowercased() {
        case "com.google.chrome", "com.google.chrome.beta", "com.google.chrome.canary", "com.google.chrome.dev": .chrome
        case "com.apple.safari", "com.apple.safaritechnologypreview": .safari
        case "com.microsoft.edgemac", "com.microsoft.edgemac.beta", "com.microsoft.edgemac.dev": .edge
        case "company.thebrowser.browser": .arc
        case "com.brave.browser", "com.brave.browser.beta": .brave
        case "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition": .firefox
        case "com.vivaldi.vivaldi": .vivaldi
        case "org.chromium.chromium": .chromium
        case "com.openai.atlas", "com.operasoftware.opera", "company.thebrowser.dia", "app.zen-browser.zen": .other
        default: nil
        }
    }
}

/// Only an accessible toolbar label is persisted. Never store the URL, page title or tab contents.
public struct BrowserTool: Codable, Equatable, Sendable, Identifiable {
    public let name: String
    public var id: String { "extension:" + name }
    public init(_ name: String) { self.name = name }
    public init?(id: String) {
        guard id.hasPrefix("extension:"), id.count > 10 else { return nil }
        self.init(String(id.dropFirst(10)))
    }
    public var shortName: String {
        let known = ["Notion", "Obsidian", "简存", "Raindrop", "Cubox", "Readwise", "沉浸式翻译"]
        return known.first { name.localizedCaseInsensitiveContains($0) } ?? name
    }
}

extension MacMouseConfiguration {
    public func browserShortcut(_ id: String, in bundle: String?) -> KeyStroke? {
        guard let bundle, BrowserFamily.match(bundle) != nil,
              BrowserTool(id: id) != nil || id == "translatePage",
              let value = browserShortcuts?[bundle]?[id],
              let stroke = ShortcutParser.parse(value),
              !stroke.modifiers.intersection([.command, .option, .control]).isEmpty else { return nil }
        return stroke
    }

    public mutating func setBrowserShortcut(_ value: String?, id: String, in bundle: String) {
        guard BrowserFamily.match(bundle) != nil, BrowserTool(id: id) != nil || id == "translatePage" else { return }
        var mappings = browserShortcuts ?? [:]
        mappings[bundle, default: [:]][id] = value
        if mappings[bundle]?.isEmpty == true { mappings[bundle] = nil }
        browserShortcuts = mappings.isEmpty ? nil : mappings
    }

    /// Freeze the row for a single press so it cannot reorder underneath the pointer.
    public func forBrowserWindow(_ visible: [BrowserTool], bundle: String? = nil) -> Self {
        guard !usesAppPanels else { return self }
        var copy = self
        let available = Set(visible.map(\.id))
        if browserTools == nil {
            let clippers = visible.filter { ["Notion", "Obsidian", "简存"].contains($0.shortName) }
            copy.browserTools = Self.browserDefaults + clippers.map(\.id)
        } else {
            copy.browserTools = browserRow.filter { BrowserTool(id: $0) == nil || available.contains($0) || browserShortcut($0, in: bundle) != nil }
        }
        return copy
    }
}
