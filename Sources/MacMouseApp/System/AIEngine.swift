import Darwin
import Foundation
import MacMouseCore

/// The installed CLI owns sign-in. User input goes exclusively through stdin.
enum AIEngine {
    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    private static let textOnly = "Return only the requested final text. Never call tools, run commands, read files, or delegate."
    private static let launchFailed = Failure("无法启动命令行工具，请检查安装路径和版本。")
    private static let requestFailed = Failure("命令行工具执行失败，请检查终端中的登录状态、模型名称和网络连接。")

    static func generate(_ prompt: String, using point: AIPoint) async throws -> String {
        try Task.checkCancellation()
        guard prompt.utf8.count <= 128 * 1024 else { throw Failure("文本过长，请分段处理。") }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure("请先输入要处理的文字。")
        }
        let custom = AIPoint.isCustom(point.id)
        guard custom ? AIDiscovery.trustedCustomFile(point.path) != nil :
                AIPoint.supported.contains(where: { $0.id == point.id }),
              point.path.hasPrefix("/"), !point.path.contains(":"),
              !point.path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              custom || URL(fileURLWithPath: point.path).lastPathComponent == point.id,
              FileManager.default.isExecutableFile(atPath: point.path) else { throw launchFailed }
        guard AIPoint.validModel(point.model),
              point.effort.isEmpty || AIPoint.efforts(for: point.id).contains(point.effort)
        else { throw Failure("模型名称或推理强度无效。") }

        let input = point.id == "agy" ? try antigravityInput(prompt) : Data(prompt.utf8)
        let text = try await run(point, input: input)
        try Task.checkCancellation()
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure("命令行工具没有返回有效的文本。")
        }
        return text.trimmingCharacters(in: .newlines)
    }

    static let codexRestrictions = [
        "--enable", "skip_host_skill_discovery", "-c", "mcp_servers={}", "-c", "project_doc_max_bytes=0"
    ] + [
        "apps", "plugins", "hooks", "memories", "multi_agent", "multi_agent_v2",
        "shell_tool", "unified_exec", "shell_snapshot", "computer_use", "browser_use",
        "image_generation", "view_image", "skill_mcp_dependency_install"
    ].flatMap { ["--disable", $0] }

    static func arguments(_ point: AIPoint, in directory: String) -> [String] {
        let model = point.model.isEmpty ? [] : ["--model", point.model]
        let effort = point.effort.isEmpty ? [] : ["--reasoning-effort", point.effort]
        if AIPoint.isCustom(point.id) { return model + effort }
        if point.id == "agy" {
            let level = point.effort.isEmpty ? [] : ["--effort", point.effort]
            return ["--no-server", "--mode", "plan", "--sandbox", "--disable-slash-commands",
                    "--input-format", "stream-json", "--output-format", "stream-json"] + model + level
        }
        if point.id == "codex" {
            let level = point.effort.isEmpty ? [] : ["-c", "model_reasoning_effort=\"\(point.effort)\""]
            return [
                "--no-daemon", "--ask-for-approval", "never", "exec",
                "--ignore-user-config", "--ignore-rules", "--skip-git-repo-check", "--ephemeral",
                "--no-read-memories", "--no-subagents", "--web-search", "disabled",
                "--sandbox", "read-only", "--color", "never", "--json",
                "-c", "developer_instructions=\"\(textOnly)\""
            ] + codexRestrictions + model + level + ["-"]
        }
        return [
            "--output-format", "plain", "--max-turns", "1", "--no-memory", "--no-subagents",
            "--disable-web-search", "--no-plan", "--tools", "", "--deny", "*",
            "--permission-mode", "dontAsk", "--sandbox", "enabled",
            "--leader-socket", directory + "/leader.sock", "--system-prompt-override", textOnly,
            "--verbatim"
        ] + model + effort + ["--single"]
    }

    /// agy --print requires a prompt argument. One newline-delimited user event
    /// keeps the selection out of argv and prevents embedded lines becoming turns.
    static func antigravityInput(_ prompt: String) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: [
            "event": "user", "message": ["content": textOnly + "\n\n" + prompt]
        ])
        data.append(0x0A)
        return data
    }

    /// A stream includes init, progress and potentially private diagnostics.
    /// Only a completed, successful turn is eligible for copying or replacement.
    static func antigravityResponse(in data: Data) throws -> String {
        struct Event: Decodable {
            struct Result: Decodable {
                let status: String
                let response: String?
                let error: String?
            }
            let event: String
            let result: Result?
        }
        let decoder = JSONDecoder()
        for line in data.split(separator: 10).reversed() {
            guard let event = try? decoder.decode(Event.self, from: line), event.event == "result" else { continue }
            guard let result = event.result, result.status == "SUCCESS" else {
                let error = event.result?.error?.lowercased() ?? ""
                if ["unauthenticated", "not logged in", "agy login", "sign in"].contains(where: error.contains) {
                    throw Failure("Antigravity 需要登录，请在终端运行 agy login。")
                }
                if ["quota", "rate limit", "resource_exhausted"].contains(where: error.contains) {
                    throw Failure("Antigravity 额度不足或请求过于频繁，请稍后重试。")
                }
                if ["unknown model", "invalid model", "unsupported model", "reasoning effort"].contains(where: error.contains) {
                    throw Failure("请在「AI 服务」检查 Antigravity 的模型和推理强度。")
                }
                throw Failure("Antigravity 未完成请求，请在「AI 服务」中测试连接。")
            }
            guard let text = result.response, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { break }
            return text
        }
        throw Failure("Antigravity 未返回最终文本，请检查 agy 版本和服务状态。")
    }

    /// `exec --json` can split any UTF-8 character or event across reads.
    /// A completed message is provisional until its turn succeeds.
    private struct CodexResponse {
        private var lineStart = 0
        private var scanned = 0
        private(set) var message: String?
        private(set) var completed = false

        mutating func read(_ output: Data, eof: Bool = false) throws {
            while let newline = output[scanned...].firstIndex(of: 10) {
                try consume(output[lineStart..<newline])
                scanned = newline + 1
                lineStart = scanned
            }
            scanned = output.endIndex
            if eof && lineStart < scanned { try consume(output[lineStart..<scanned]) }
        }

        private mutating func consume(_ line: Data) throws {
            guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
            switch event["type"] as? String {
            case "turn.started":
                message = nil
                completed = false
            case "turn.failed", "turn.interrupted", "turn.cancelled", "turn.aborted", "error":
                throw requestFailed
            case "item.completed":
                guard let item = event["item"] as? [String: Any] else { return }
                switch item["type"] as? String {
                case "error":
                    // Codex emits feature warnings as error items before the turn.
                    guard item["severity"] as? String == "warning" else { throw requestFailed }
                case "agent_message":
                    guard !completed else { throw requestFailed }
                    message = item["phase"] as? String == "commentary" ? nil : item["text"] as? String
                default: break
                }
            case "turn.completed":
                guard event["error"] == nil || event["error"] is NSNull,
                      event["status"] == nil || event["status"] as? String == "completed",
                      let message, !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { throw requestFailed }
                completed = true
            default: break
            }
        }
    }

    /// Use a separate process group so cancellation also stops a CLI's child processes.
    static func launch(_ point: AIPoint, in directory: String, stdin: Int32, stdout: Int32,
                       serverArguments: [String]? = nil) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw launchFailed }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { throw launchFailed }
        defer { posix_spawnattr_destroy(&attributes) }
        let flags = Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP)
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawn_file_actions_addchdir_np(&actions, directory) == 0,
              posix_spawn_file_actions_adddup2(&actions, stdin, STDIN_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, stdout, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0
        else { throw launchFailed }

        // Don't inherit shell startup hooks, API keys or debugging environment variables.
        let bin = URL(fileURLWithPath: point.path).deletingLastPathComponent().path
        let environment = [
            "HOME=\(FileManager.default.homeDirectoryForCurrentUser.path)",
            "PATH=\(bin):/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "TMPDIR=\(directory)/", "LANG=en_US.UTF-8", "TERM=dumb", "NO_COLOR=1"
        ]
        let arguments = [point.path] + (serverArguments ?? arguments(point, in: directory))
        let argv = arguments.map { strdup($0) }
        let envp = environment.map { strdup($0) }
        defer { (argv + envp).forEach { free($0) } }
        guard !argv.contains(nil), !envp.contains(nil) else { throw launchFailed }
        var pid: pid_t = 0
        guard posix_spawn(&pid, point.path, &actions, &attributes, argv + [nil], envp + [nil]) == 0 else {
            throw launchFailed
        }
        return pid
    }

    /// Drain stdout while sending stdin. Nonblocking descriptors avoid pipe deadlocks if a
    /// CLI writes a large banner, stops reading, or exits before it consumes the request.
    private static func run(_ point: AIPoint, input: Data) async throws -> String? {
        var template = Array("/tmp/macmouse-ai.XXXXXXXX".utf8CString)
        guard let path = mkdtemp(&template) else { throw Failure("无法创建临时工作目录。") }
        let directory = String(cString: path)
        var handedOff = false
        let request = Pipe()
        let response = Pipe()
        let writer = request.fileHandleForWriting
        let reader = response.fileHandleForReading
        defer {
            try? writer.close()
            if !handedOff {
                try? reader.close()
                try? FileManager.default.removeItem(atPath: directory)
            }
        }
        let send = writer.fileDescriptor
        let receive = reader.fileDescriptor
        guard fcntl(send, F_SETNOSIGPIPE, 1) == 0, fcntl(send, F_SETFL, O_NONBLOCK) == 0,
              fcntl(receive, F_SETFL, O_NONBLOCK) == 0 else { throw launchFailed }
        try Task.checkCancellation()
        let pid = try launch(point, in: directory, stdin: request.fileHandleForReading.fileDescriptor,
                             stdout: response.fileHandleForWriting.fileDescriptor)
        var exited = false
        defer {
            if !exited && !handedOff {
                kill(-pid, SIGKILL)
                while waitpid(pid, nil, 0) == -1 && errno == EINTR {}
            }
        }
        try? request.fileHandleForReading.close()
        try? response.fileHandleForWriting.close()
        let deadline = ContinuousClock.now + .seconds(120)
        var sent = 0
        var output = Data()
        var codex = CodexResponse()
        var buffer = [UInt8](repeating: 0, count: 16384)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure("命令行工具响应超时，请稍后重试。") }
            if sent < input.count {
                let n = input.withUnsafeBytes { bytes in
                    Darwin.write(send, bytes.baseAddress?.advanced(by: sent), bytes.count - sent)
                }
                if n > 0 {
                    sent += n
                    if sent == input.count { try? writer.close() }
                } else if n < 0 && errno != EAGAIN && errno != EINTR {
                    throw requestFailed
                }
            }
            let n = Darwin.read(receive, &buffer, buffer.count)
            if n > 0 {
                guard output.count + n <= 2 * 1024 * 1024 else { throw Failure("命令行工具的输出过大。") }
                output.append(contentsOf: buffer.prefix(n))
                if point.id == "codex" { try codex.read(output) }
                continue
            }
            if n < 0 && errno == EINTR { continue }
            if n < 0 && errno != EAGAIN { throw requestFailed }
            if exited {
                switch point.id {
                case "agy": return try antigravityResponse(in: output)
                case "codex":
                    // Older CLIs may omit turn.completed or the final newline.
                    // Only a successful process exit can authorize this fallback.
                    try codex.read(output, eof: true)
                    return codex.message
                default: return String(data: output, encoding: .utf8)
                }
            }

            var status: Int32 = 0
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid {
                exited = true
                if point.id == "agy", status != 0 {
                    let signal = status & 0x7f
                    if signal != 0 { throw Failure("Antigravity 运行中断，请重试。") }
                    throw Failure("Antigravity 退出（代码 \(status >> 8)），请在「AI 服务」中重新检测 agy。")
                }
                guard status == 0, sent == input.count else { throw requestFailed }
                continue  // Drain any final bytes written between read() and waitpid().
            }
            if result == -1 && errno != EINTR {
                exited = errno == ECHILD
                throw requestFailed
            }
            if result == 0, sent == input.count, codex.completed {
                // The turn succeeded and all buffered events have been checked.
                // Keep the work directory and pipe alive during CLI shutdown.
                handedOff = true
                Task.detached(priority: .utility) {
                    await reap(pid, reader: reader, directory: directory)
                }
                return codex.message
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func reap(_ pid: pid_t, reader: FileHandle, directory: String) async {
        defer {
            try? reader.close()
            try? FileManager.default.removeItem(atPath: directory)
        }
        let deadline = ContinuousClock.now + .seconds(5)
        var buffer = [UInt8](repeating: 0, count: 16384)
        while ContinuousClock.now < deadline {
            let result = waitpid(pid, nil, WNOHANG)
            if result == pid || (result == -1 && errno != EINTR) { return }
            if Darwin.read(reader.fileDescriptor, &buffer, buffer.count) <= 0 {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        kill(-pid, SIGKILL)
        while waitpid(pid, nil, 0) == -1 && errno == EINTR {}
    }
}
