import Foundation

public final class ConfigStore: @unchecked Sendable {
    public let baseDirectory: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public var configFileURL: URL {
        baseDirectory.appendingPathComponent("config.json")
    }

    public init(
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            self.baseDirectory = appSupport.appendingPathComponent("MacMouse", isDirectory: true)
        }

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder = enc
        self.decoder = JSONDecoder()
    }

    public func ensureDirectories() throws {
        try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    }

    public func load() -> MacMouseConfiguration {
        guard let data = try? Data(contentsOf: configFileURL),
              let decoded = try? decoder.decode(MacMouseConfiguration.self, from: data) else {
            return .default
        }
        return upgraded(decoded, importing: false).applyingMousePolicy()
    }

    public func save(_ configuration: MacMouseConfiguration) throws {
        try ensureDirectories()
        let data = try encoder.encode(configuration.applyingMousePolicy())
        try data.write(to: configFileURL, options: .atomic)
    }

    public func exportJSONData(for configuration: MacMouseConfiguration) throws -> Data {
        try encoder.encode(configuration.applyingMousePolicy())
    }

    public func importJSONData(_ data: Data) throws -> MacMouseConfiguration {
        let decoded = upgraded(try decoder.decode(MacMouseConfiguration.self, from: data), importing: true).applyingMousePolicy()
        try save(decoded)
        return decoded
    }

    private func upgraded(_ saved: MacMouseConfiguration, importing: Bool) -> MacMouseConfiguration {
        guard (1...4).contains(saved.schemaVersion) else { return saved }
        var result = upgradingMenus(saved)
        // Legacy installations stored the ROG-only default even without a user
        // choice. Adopt shared mappings on upgrade, but honor an explicit import.
        if !importing, saved.schemaVersion < 4 { result.preferences.deviceScope = .allExternalMice }
        // Until schema 5 the old checkbox was ignored and always enabled.
        result.preferences.doubleRightClickToCollect = true
        result.schemaVersion = MacMouseConfiguration.currentSchemaVersion
        return result
    }

    /// Only replace untouched 1.8 and 1.9 scenes. Removed, reordered, renamed, disabled
    /// and empty menus all reflect explicit choices. Never repopulate them.
    private func upgradingMenus(_ saved: MacMouseConfiguration) -> MacMouseConfiguration {
        guard saved.schemaVersion == 1 || saved.schemaVersion == 2 else { return saved }
        var result = saved
        let previous: [FinderScene: [String]] = saved.schemaVersion == 2 ? [
            .space: ["new", "saveClipboard", "path", "favorites", "terminal"]
        ] : [
            .space: ["new", "path", "terminal"], .file: ["path", "filename", "app"],
            .folder: ["path", "filename", "terminal"], .many: ["path", "filename", "rename"]
        ]
        for (scene, ids) in previous where saved.menu[scene] == ids.map({ FinderMenuEntry(id: $0) }) {
            result.menu[scene] = MacMouseConfiguration.default.menu[scene]
        }
        return result
    }

    /// Builds a non-sensitive menu snapshot (opaque IDs, display titles, enabled flag, main/more level, isCustom flag)
    /// for publishing to the sandbox-accessible named local NSPasteboard.
    /// Includes both supported built-in Finder actions and configured user custom actions (never leaks shortcut/URL/command targets).
    public func buildMenuSnapshot(from configuration: MacMouseConfiguration) -> FinderSyncMenuSnapshot {
        var scenes: [String: [FinderSyncMenuItemSnapshot]] = [:]
        for scene in FinderScene.allCases {
            scenes[scene.rawValue] = configuration.menuEntries(for: scene)
                .filter { FinderMenuAvailability.isSupportedInFinderMenu(actionID: $0.id, customActions: configuration.customActions) }
                .filter { $0.id != "addToBasket" || configuration.preferences.fileBasketEnabled }
                .map { entry in
                    let isCustom = configuration.customActions[entry.id] != nil
                    return FinderSyncMenuItemSnapshot(
                        id: entry.id,
                        title: entry.displayTitle(customActions: configuration.customActions),
                        enabled: entry.enabled,
                        level: entry.level.rawValue,
                        isCustom: isCustom
                    )
                }
        }
        return FinderSyncMenuSnapshot(
            updatedAt: Date().timeIntervalSince1970,
            enabled: configuration.preferences.enabled,
            scenes: scenes
        )
    }

    public func encodeMenuSnapshot(from configuration: MacMouseConfiguration) throws -> Data {
        try encoder.encode(buildMenuSnapshot(from: configuration))
    }
}
