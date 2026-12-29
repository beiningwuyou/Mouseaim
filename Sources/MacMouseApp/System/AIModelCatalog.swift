import Foundation
import MacMouseCore

struct AIModelChoice: Equatable, Sendable, Identifiable {
    let id: String
    var efforts: [String] = []
}

/// Decode only model metadata. Never retain account identities or pass the user's
/// CLI configuration (plugins, hooks, providers, etc.) to the execution process.
struct AIModelCatalog: Equatable, Sendable {
    var choices: [String: [AIModelChoice]] = [:]
    var codexModel = ""
    var codexEffort = ""

    static func load(at home: URL = FileManager.default.homeDirectoryForCurrentUser) async -> Self {
        func data(_ relative: String) -> Data? {
            let url = home.appendingPathComponent(relative)
            guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .isSymbolicLinkKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
                  size < 8 * 1024 * 1024 else { return nil }
            return try? Data(contentsOf: url)
        }
        var catalog = Self()
        if let cache = data(".codex/models_cache.json") {
            struct Cache: Decodable {
                struct Model: Decodable {
                    struct Level: Decodable { let effort: String }
                    let slug: String
                    let visibility: String?
                    let supported_reasoning_levels: [Level]?
                }
                let models: [Model]
            }
            let models = (try? JSONDecoder().decode(Cache.self, from: cache))?.models ?? []
            var seen = Set<String>()
            catalog.choices["codex"] = models.compactMap { entry in
                guard entry.visibility != "hide", !entry.slug.isEmpty, AIPoint.validModel(entry.slug),
                      seen.insert(entry.slug).inserted else { return nil }
                let levels = entry.supported_reasoning_levels?.map(\.effort)
                    .filter(AIPoint.efforts(for: "codex").contains) ?? []
                return AIModelChoice(id: entry.slug, efforts: levels)
            }
        }
        if let cache = data(".grok/agent-host/models_cache.json") {
            struct Cache: Decodable {
                struct Model: Decodable { let name: String?; let serverModelName: String? }
                let models: [String: Model]
            }
            let models = (try? JSONDecoder().decode(Cache.self, from: cache))?.models ?? [:]
            let ids = Set(models.values.compactMap { $0.serverModelName ?? $0.name })
            catalog.choices["grok"] = ids.sorted().filter { !$0.isEmpty && AIPoint.validModel($0) }
                .map { AIModelChoice(id: $0) }
        }
        if let config = data(".codex/config.toml"), let text = String(data: config, encoding: .utf8) {
            // Only top-level, quoted scalar values. Ignore tables and free-form options.
            for raw in text.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[") { break }
                let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2, ["model", "model_reasoning_effort"].contains(parts[0]),
                      let quote = parts[1].first, quote == "\"" || quote == "'",
                      let last = parts[1].dropFirst().firstIndex(of: quote) else { continue }
                let value = String(parts[1].dropFirst()[..<last])
                if parts[0] == "model", AIPoint.validModel(value) { catalog.codexModel = value }
                if parts[0] == "model_reasoning_effort", AIPoint.efforts(for: "codex").contains(value) {
                    catalog.codexEffort = value
                }
            }
        }
        return catalog
    }

    func levels(service: String, model: String) -> [String] {
        let selected = service == "codex" && model.isEmpty ? codexModel : model
        let levels = choices[service]?.first(where: { $0.id == selected })?.efforts ?? []
        return levels.isEmpty ? AIPoint.efforts(for: service) : levels
    }

    /// The CLI's full list of valid strings is not evidence of model support.
    private func quickEffort(for model: String) -> String? {
        guard let choice = choices["codex"]?.first(where: { $0.id == model }) else { return nil }
        return ["none", "minimal", "low"].first(where: choice.efforts.contains)
    }

    var fastCodex: (model: String, effort: String)? {
        firstLowEffortModel(["gpt-6-luna", "gpt-6.1-terra", "gpt-6.2-sol", "gpt-5.6-luna"])
    }

    var capableCodex: (model: String, effort: String)? {
        firstLowEffortModel(["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6-astra"])
    }

    private func firstLowEffortModel(_ models: [String]) -> (model: String, effort: String)? {
        for model in models {
            if let effort = quickEffort(for: model) { return (model, effort) }
        }
        return nil
    }

    func configured(_ point: AIPoint, settings: AISettings, for skill: AISkill? = nil) -> AIPoint {
        var result = point
        if point.id == "codex", settings.codexSpeedPreferred == true, let fastCodex {
            let selected = skill?.prefersCapableCodex == true ? (capableCodex ?? fastCodex) : fastCodex
            result.model = selected.model
            result.effort = selected.effort
            return result
        }
        result.model = settings.models[point.id] ?? (point.id == "codex" ? codexModel : "")
        let organizing = point.id == "codex" && skill?.id == AISkill.organizeSelection.id && skill?.serviceID == "codex"
        // The legacy organizer keeps the user's pinned model and its own fallback.
        if organizing, settings.models[point.id]?.isEmpty != false,
           quickEffort(for: "gpt-6-luna") != nil {
            result.model = "gpt-6-luna"
        }
        if organizing, let effort = quickEffort(for: result.model) {
            result.effort = effort
        } else if organizing, levels(service: point.id, model: result.model).contains("low") {
            result.effort = "low"
        } else if let effort = settings.efforts?[point.id] {
            result.effort = effort
        } else if point.id == "codex", result.model == codexModel,
                  levels(service: point.id, model: result.model).contains(codexEffort) {
            result.effort = codexEffort
        }
        return result
    }

    /// Allow only model identifiers, not headers, diagnostics or terminal escape codes.
    static func parseList(_ output: String) -> [AIModelChoice] {
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline).prefix(256).compactMap { row in
            let clean = row.trimmingCharacters(in: CharacterSet(charactersIn: " \t•*-✓"))
            let firstColumn = clean.components(separatedBy: "\t").first?.components(separatedBy: "  ").first ?? ""
            let model = firstColumn.components(separatedBy: " - ").first?.trimmingCharacters(in: .whitespaces) ?? ""
            guard AIPoint.validModel(model), !model.contains(":"), !model.isEmpty,
                  model.contains(where: { $0.isNumber }) || model.contains("-"),
                  seen.insert(model).inserted else { return nil }
            return AIModelChoice(id: model)
        }
    }
}
