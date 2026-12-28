import Darwin
import Foundation
import MacMouseCore

/// Settings-only suggestions. A manifest cannot establish that an extension is
/// enabled, visible in a particular window, or safe to invoke. AX still decides.
enum BrowserManifests {
    static func discover(_ family: BrowserFamily) async -> [BrowserTool] {
        let path: String
        switch family {
        case .chrome: path = "Google/Chrome"
        case .edge: path = "Microsoft Edge"
        case .brave: path = "BraveSoftware/Brave-Browser"
        case .chromium: path = "Chromium"
        case .vivaldi: path = "Vivaldi"
        case .arc: path = "Arc/User Data"
        case .safari, .firefox, .other: return []
        }
        let root = URL.applicationSupportDirectory.appendingPathComponent(path, isDirectory: true)
        return await Task.detached(priority: .utility) {
            scan(root: root, languages: Locale.preferredLanguages)
        }.value
    }

    /// Never consult Local State, Preferences or the active page to choose a
    /// profile. A second user profile makes the installed list ambiguous.
    static func scan(root: URL, languages: [String]) -> [BrowserTool] {
        guard root.isFileURL, let profiles = entries(root), profiles.contains("Default"),
              !profiles.contains(where: { $0.hasPrefix("Profile ") || $0 == "Guest Profile" }) else { return [] }
        let extensions = root.appendingPathComponent("Default/Extensions", isDirectory: true)
        guard let ids = entries(extensions) else { return [] }
        var budget = 12 * 1024 * 1024
        var names = Set<String>()
        for id in ids.sorted() where id.wholeMatch(of: /[a-p]{32}/) != nil {
            if budget <= 0 || Task.isCancelled { break }
            let directory = extensions.appendingPathComponent(id, isDirectory: true)
            // The previous version can linger on disk during an update.
            guard let versions = entries(directory),
                  let newest = versions.filter({ $0.wholeMatch(of: /[0-9]{1,5}(\.[0-9]{1,5}){0,3}(_[0-9]{1,6})?/) != nil })
                    .max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else { continue }
            let package = directory.appendingPathComponent(newest, isDirectory: true)
            guard let manifest = json(package.appendingPathComponent("manifest.json"), limit: 262_144, budget: &budget),
                  hasToolbarAction(manifest), let name = name(manifest, package, languages, &budget) else { continue }
            let label = name.trimmingCharacters(in: .whitespaces)
            guard label.utf8.count <= 384, !label.contains("__MSG_"),
                  label.rangeOfCharacter(from: .controlCharacters) == nil,
                  label.rangeOfCharacter(from: .newlines) == nil,
                  let action = BrowserToolbar.actionID(name: label, inExtensions: true),
                  let tool = BrowserTool(id: action) else { continue }
            names.insert(tool.name)
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map(BrowserTool.init)
    }

    private static func hasToolbarAction(_ manifest: [String: Any]) -> Bool {
        guard manifest["theme"] == nil, manifest["app"] == nil else { return false }
        switch manifest["manifest_version"] as? Int {
        case 3: return manifest["action"] is [String: Any]
        case 2: return manifest["browser_action"] is [String: Any] || manifest["page_action"] is [String: Any]
        default: return false
        }
    }

    private static func name(_ manifest: [String: Any], _ package: URL, _ languages: [String],
                             _ budget: inout Int) -> String? {
        guard let name = manifest["name"] as? String, name.utf8.count <= 384 else { return nil }
        guard let reference = name.wholeMatch(of: /__MSG_([A-Za-z0-9_]{1,128})__/) else { return name }
        guard let fallback = manifest["default_locale"] as? String,
              fallback.wholeMatch(of: /[a-zA-Z]{2,3}(_[A-Za-z]{2,4}|_[0-9]{3})?/) != nil else { return nil }
        let key = reference.1.lowercased()
        var locales = [String]()
        for language in languages.prefix(3) {
            let parsed = Locale.Language(identifier: language)
            guard let code = parsed.languageCode?.identifier else { continue }
            if code == "zh" {
                locales.append(parsed.script?.identifier == "Hant" ? "zh_TW" : "zh_CN")
            } else if let region = parsed.region?.identifier {
                locales.append("\(code)_\(region)")
            }
            locales.append(code)
        }
        locales.append(fallback)
        var tried = Set<String>()
        for locale in locales where tried.insert(locale).inserted {
            guard locale.wholeMatch(of: /[a-zA-Z]{2,3}(_[A-Za-z]{2,4}|_[0-9]{3})?/) != nil else { continue }
            let file = package.appendingPathComponent("_locales/\(locale)/messages.json")
            guard let messages = json(file, limit: 1_048_576, budget: &budget),
                  let entry = messages.first(where: { $0.key.lowercased() == key })?.value as? [String: Any],
                  let value = entry["message"] as? String, !value.isEmpty else { continue }
            return value
        }
        return nil
    }

    /// O_NOFOLLOW_ANY rejects symbolic links in every component, including a
    /// replaced profile or locale directory. Never recurse into an extension.
    private static func entries(_ directory: URL) -> [String]? {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        guard let stream = fdopendir(fd) else { close(fd); return nil }
        defer { closedir(stream) }
        var result = [String]()
        while result.count < 512 {
            errno = 0
            guard let item = readdir(stream) else { return errno == 0 ? result : nil }
            let length = Int(item.pointee.d_namlen)
            let name = withUnsafeBytes(of: &item.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
            if name != "." && name != ".." { result.append(name) }
        }
        return nil
    }

    private static func json(_ file: URL, limit: Int, budget: inout Int) -> [String: Any]? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= min(limit, budget) else { return nil }
        let size = Int(info.st_size)
        budget -= size
        let reader = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? reader.read(upToCount: size), data.count == size else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
