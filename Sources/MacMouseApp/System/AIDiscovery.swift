import Darwin
import Foundation
import MacMouseCore

/// Probe only recognized native tools, in a disposable home. Other commands
/// are listed passively and never launched as part of discovery.
enum AIDiscovery {
    private enum Tool: String, Sendable, CaseIterable {
        case codex, agy, grok
        var name: String { AIPoint.supported.first { $0.id == rawValue }?.name ?? rawValue }
    }

    private enum Failure: LocalizedError {
        case invalid, incompatible, timeout, failed
        var errorDescription: String? {
            switch self {
            case .invalid: "请选择受信任的本机可执行文件，检查名称与文件权限。"
            case .incompatible: "工具名称、版本或参数不兼容。请检查所选文件，或更新本机 CLI。"
            case .timeout: "检查本机 CLI 超时，请确认它能正常启动。"
            case .failed: "无法检查本机 CLI，请确认它可以执行。"
            }
        }
    }

    private static let chatGPT = "/Applications/ChatGPT.app/Contents/Resources/codex-cli"
    private static let bundled = chatGPT + "/CodexCLI.app/Contents/MacOS/codex"

    static func discover(excluding ignored: Set<String> = []) async -> [AIPoint] {
        async let codex = ignored.contains("codex") ? nil : find(.codex)
        async let grok = ignored.contains("grok") ? nil : find(.grok)
        async let agy = ignored.contains("agy") ? nil : find(.agy)
        return await [codex, agy, grok].compactMap { $0 }
    }

    static func inspect(path: String, id: String) async throws -> AIPoint {
        if AIPoint.isCustom(id) {
            guard let url = trustedCustomFile(path) else { throw Failure.invalid }
            return AIPoint(id: id, name: url.lastPathComponent, path: url.path)
        }
        guard let tool = Tool(rawValue: id), let binary = executable(path, tool: tool) else {
            throw Failure.invalid
        }
        return try await probe(binary, tool: tool, deadline: .now + .seconds(5))
    }

    private static func find(_ tool: Tool) async -> AIPoint? {
        let deadline = ContinuousClock.now + .seconds(6)
        var seen = Set<String>()
        for path in candidates(tool) {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
            guard let url = executable(path, tool: tool),
                  seen.insert(url.resolvingSymlinksInPath().path).inserted else { continue }
            if let point = try? await probe(url, tool: tool, deadline: deadline) { return point }
        }
        return nil
    }

    /// Only a file selected in Settings can become a generic stdin/stdout endpoint.
    static func trustedCustomFile(_ path: String) -> URL? {
        guard path.hasPrefix("/"), !path.hasPrefix("//"), path.utf8.count < Int(MAXPATHLEN),
              !path.contains(":"), path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let real = url.resolvingSymlinksInPath()
        let disallowed = ["claude", "cc-switch", "ccswitch", "memmy"]
        let system = ["/bin/", "/sbin/", "/usr/bin/", "/usr/sbin/", "/System/"]
        let interpreters = ["sh", "zsh", "ksh", "fish", "bash", "python", "ruby", "perl", "swift", "node", "lua", "php", "bun", "osascript"]
        guard ![url, real].contains(where: { item in
            disallowed.contains { item.path.lowercased().contains($0) } ||
            system.contains { item.path.hasPrefix($0) } ||
            interpreters.contains { item.lastPathComponent.lowercased().hasPrefix($0) }
        }), !AIPoint.supported.contains(where: { $0.id == url.lastPathComponent }),
              native(real) else { return nil }
        return url
    }

    static func otherTools() async -> [String] {
        let names = ["aider", "amp", "copilot", "crush", "cursor-agent", "droid", "gemini", "goose", "kimi",
                     "llm", "lmstudio", "lms", "ollama", "opencode", "pi", "qwen", "vibe"]
        let bins = searchDirectories()
        let primary = Set(Tool.allCases.flatMap { candidates($0) }.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path })
        return names.compactMap { name in
            bins.lazy.map { $0 + "/" + name }.first { path in
                FileManager.default.isExecutableFile(atPath: path) &&
                !primary.contains(URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
            }
        }
    }

    private static func searchDirectories() -> [String] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var bins = [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.npm-global/bin",
                    home + "/.bun/bin", home + "/.cargo/bin", home + "/.volta/bin", home + "/bin", home + "/.opencode/bin"]
        do {
            // fnm's per-shell multishell links disappear on logout. Prefer the
            // installed Node versions, newest first, and the terminal CLI over bundled builds.
            for base in ["/.local/share/fnm/node-versions", "/Library/Application Support/fnm/node-versions",
                         "/.fnm/node-versions", "/.nvm/versions/node"] {
                let root = home + base
                let versions = (try? fm.contentsOfDirectory(atPath: root)) ?? []
                let suffix = base.hasSuffix("/node") ? "/bin" : "/installation/bin"
                bins += versions.filter { $0.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil }
                    .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                    .prefix(12).map { root + "/" + $0 + suffix }
            }
        }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        // Skip relative paths, writable temporary directories and ephemeral shell shims.
        bins += path.split(separator: ":").map(String.init).filter {
            $0.hasPrefix("/") && $0.hasSuffix("/bin") && !$0.contains("/../") &&
            !$0.hasPrefix("/tmp/") && !$0.hasPrefix("/private/var/") && !$0.contains("fnm_multishells")
        }
        var seen = Set<String>()
        return bins.filter { seen.insert($0).inserted }
    }

    private static func candidates(_ tool: Tool) -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var bins = searchDirectories()
        bins.insert(home + "/.\(tool.rawValue)/bin", at: 1)
        var paths = bins.map { $0 + "/" + tool.rawValue }
        if tool == .codex {
            paths += ["/Applications/Codex.app/Contents/Resources/codex", bundled]
        }
        return paths
    }

    private static func executable(_ path: String, tool: Tool) -> URL? {
        guard !path.isEmpty, path.utf8.count < Int(MAXPATHLEN), !path.contains(":"),
              path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var absolute = path.hasPrefix("~/") ? home + path.dropFirst() : path
        guard absolute.hasPrefix("/"), !absolute.hasPrefix("//") else { return nil }
        if tool == .codex, [chatGPT, chatGPT + "/bin/codex"].contains(absolute) { absolute = bundled }
        let url = URL(fileURLWithPath: absolute, isDirectory: false).standardizedFileURL
        let real = url.resolvingSymlinksInPath()
        if tool == .codex && real.path.hasSuffix("/node_modules/@openai/codex/bin/codex.js")
            && ["codex", "codex.js"].contains(url.lastPathComponent) {
            // Recognize the npm shim by location only. Never run it or rely on
            // /usr/bin/env node. A saved native path is itself a valid candidate.
            return codexPackageBinary(real.deletingLastPathComponent().deletingLastPathComponent())
        }

        guard url.lastPathComponent == tool.rawValue else { return nil }
        let name = real.lastPathComponent
        switch tool {
        case .codex:
            guard ["codex", "codex-aarch64-apple-darwin", "codex-x86_64-apple-darwin"].contains(name) else { return nil }
        case .agy:
            guard name == "agy" else { return nil }
        case .grok:
            let download = real.deletingLastPathComponent().path == home + "/.grok/downloads"
                && name.hasPrefix("agent-host-") && name.contains("-macos-")
            guard name == "grok" || download else { return nil }
        }
        return native(real) ? url : nil
    }

    private static func codexPackageBinary(_ root: URL) -> URL? {
        #if arch(arm64)
        let package = "codex-darwin-arm64", triple = "aarch64-apple-darwin"
        #else
        let package = "codex-darwin-x64", triple = "x86_64-apple-darwin"
        #endif
        let roots = [root.appendingPathComponent("node_modules/@openai/" + package),
                     root.deletingLastPathComponent().appendingPathComponent(package), root]
        for base in roots {
            for suffix in ["bin/codex", "codex/codex"] {
                let binary = base.appendingPathComponent("vendor/\(triple)/\(suffix)").resolvingSymlinksInPath()
                if binary.lastPathComponent == "codex", native(binary) { return binary }
            }
        }
        return nil
    }

    private static func native(_ url: URL) -> Bool {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: url.path),
              (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true,
              let attributes = try? fm.attributesOfItem(atPath: url.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let owner = attributes[.ownerAccountID] as? NSNumber,
              owner.uint32Value == getuid() || owner.uint32Value == 0,
              let mode = attributes[.posixPermissions] as? NSNumber, mode.intValue & 0o6022 == 0,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 4) else { return false }
        // Mach-O 64, universal and universal 64. Reject scripts before launching.
        return [Data([0xcf, 0xfa, 0xed, 0xfe]), Data([0xca, 0xfe, 0xba, 0xbe]),
                Data([0xca, 0xfe, 0xba, 0xbf])].contains(header)
    }

    private static func probe(_ url: URL, tool: Tool, deadline: ContinuousClock.Instant) async throws -> AIPoint {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("MacMouse-probe-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        let versionOutput = try await run(url, ["--version"], work, deadline)
        let words = versionOutput.split(whereSeparator: \.isWhitespace)
        let version: String
        if tool == .agy, let first = words.first {
            version = String(first)
        } else {
            guard words.count >= 2, words[0] == (tool == .codex ? "codex-cli" : "grok") else { throw Failure.incompatible }
            version = String(words[1])
        }
        guard version.count <= 64,
              version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+([-+][a-zA-Z0-9.+-]+)?$"#,
                            options: .regularExpression) != nil else { throw Failure.incompatible }

        // Antigravity writes its usage text to stderr even on a successful --help.
        let main = try await run(url, ["--help"], work, deadline, includeErrors: tool == .agy)
        switch tool {
        case .codex:
            try require(main, usage: "codex", flags: ["--no-daemon", "--ask-for-approval"])
            let exec = try await run(url, ["exec", "--help"], work, deadline)
            try require(exec, usage: "codex exec", flags: [
                "--ignore-user-config", "--ignore-rules", "--no-read-memories", "--no-subagents",
                "--skip-git-repo-check", "--ephemeral", "--web-search", "--sandbox", "--color",
                "--json", "--enable", "--disable", "-c", "--model"
            ])
        case .agy:
            try require(main, usage: "agy", flags: [
                "--output-format", "--model", "--effort", "--mode", "--no-server",
                "--sandbox", "--disable-slash-commands", "--input-format"
            ])
            guard main.contains("stream-json") else { throw Failure.incompatible }
        case .grok:
            try require(main, usage: "grok", flags: [
                "--single", "--output-format", "--permission-mode", "--deny", "--tools", "--max-turns",
                "--no-memory", "--no-subagents", "--disable-web-search", "--sandbox", "--model",
                "--no-plan", "--reasoning-effort", "--leader-socket", "--system-prompt-override", "--verbatim"
            ])
        }
        return AIPoint(id: tool.rawValue, name: tool.name, path: url.path, version: version)
    }

    private static func require(_ help: String, usage: String, flags: Set<String>) throws {
        let lines = help.split(whereSeparator: \.isNewline)
        let options = lines.filter { $0.drop(while: \.isWhitespace).first == "-" }
            .flatMap { $0.split { $0.isWhitespace || $0 == "," || $0 == "=" } }.map(String.init)
        let signature = usage == "agy" ? "Usage of agy:" : "Usage: \(usage) [OPTIONS]"
        guard help.contains(signature), flags.isSubset(of: Set(options)) else {
            throw Failure.incompatible
        }
    }

    /// Runs only on explicit request. "models" may refresh the account's list online.
    static func listModels(_ point: AIPoint) async throws -> [AIModelChoice] {
        guard point.id == "agy" || point.id == "grok" else { throw Failure.invalid }
        let verified = try await inspect(path: point.path, id: point.id)
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("MacMouse-models-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        let output = try await run(URL(fileURLWithPath: verified.path), ["models"], work, .now + .seconds(15),
                                   authenticated: true)
        let models = AIModelCatalog.parseList(output)
        guard !models.isEmpty else { throw Failure.failed }
        return models
    }

    private static func run(_ url: URL, _ args: [String], _ work: URL,
                            _ deadline: ContinuousClock.Instant, includeErrors: Bool = false,
                            authenticated: Bool = false) async throws -> String {
        try Task.checkCancellation()
        let stop = min(deadline, ContinuousClock.now + .seconds(authenticated ? 15 : 2))
        guard ContinuousClock.now < stop else { throw Failure.timeout }
        let process = Process(), pipe = Pipe()
        let reader = pipe.fileHandleForReading
        defer { try? reader.close() }
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw Failure.failed }
        process.executableURL = url
        process.arguments = args
        process.currentDirectoryURL = work
        process.environment = ["HOME": authenticated ? FileManager.default.homeDirectoryForCurrentUser.path : work.path, "TMPDIR": work.path, "PATH": "/usr/bin:/bin",
                               "LANG": "en_US.UTF-8", "TERM": "dumb", "NO_COLOR": "1", "CI": "1"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = includeErrors ? pipe : FileHandle.nullDevice
        do { try process.run() } catch { throw Failure.failed }
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }

        // Drain while the process is running. Bound output even if a broken CLI
        // floods its pipe or never closes it. No synchronous waitUntilExit().
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < stop else { throw Failure.timeout }
            let n = read(fd, &chunk, chunk.count)
            if n > 0 {
                guard data.count + n <= 64 * 1024 else { throw Failure.failed }
                data.append(contentsOf: chunk.prefix(n))
            } else if n == 0 && !process.isRunning {
                break
            } else if n < 0 && errno != EAGAIN && errno != EINTR {
                throw Failure.failed
            } else {
                try await Task.sleep(for: .milliseconds(12))
            }
        }
        guard process.terminationStatus == 0, let output = String(data: data, encoding: .utf8) else {
            throw Failure.failed
        }
        return output
    }
}
