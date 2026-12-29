import Darwin
import Foundation

/// Read only URLs from a Finder selection or explicit file drop/paste, never path-like text.
struct AIFileInput: Sendable, Equatable {
    let name: String
    let text: String

    enum Failure: LocalizedError {
        case selection, unavailable, localOnly, protected, unsupported, tooLarge, empty, changed

        var errorDescription: String? {
            switch self {
            case .selection: "请在访达中选中一个文本文件。"
            case .unavailable: "无法读取所选文件，请检查访问权限或打开文件选择正文。"
            case .localOnly: "请先将文件下载到本机，再重新选择。"
            case .protected: "已跳过隐藏文件或可能含密钥的文件。"
            case .unsupported: "请选择 UTF-8 纯文本文件，例如 Markdown、TXT 或代码文件。"
            case .tooLarge: "文件超过 64 KB，请打开文件并选择要处理的段落。"
            case .empty: "所选文件没有可处理的正文。"
            case .changed: "读取期间文件已变化，请重新选择。"
            }
        }
    }

    private static let extensions: Set<String> = [
        "md", "markdown", "mdx", "txt", "text", "rst", "csv", "tsv", "log", "json", "jsonl",
        "yaml", "yml", "toml", "xml", "html", "htm", "css", "scss", "vue", "js", "jsx", "mjs",
        "ts", "tsx", "swift", "m", "mm", "c", "cc", "cpp", "h", "hpp", "java", "kt", "cs", "go",
        "rs", "py", "rb", "php", "sh", "bash", "zsh", "sql", "lua", "dart", "diff", "patch"
    ]
    private static let sensitive: Set<String> = [
        "env", "key", "keys", "pem", "p12", "secret", "secrets", "password", "passwords",
        "credential", "credentials", "token", "tokens", "auth", "rsa", "ed25519", "ecdsa"
    ]

    @concurrent static func read(_ urls: [URL]) async throws -> Self {
        try Task.checkCancellation()
        guard urls.count == 1, let url = urls.first else { throw Failure.selection }
        let original = url.path
        guard url.isFileURL, ["", "localhost"].contains(url.host ?? ""),
              original.hasPrefix("/"), !original.utf8.contains(0) else { throw Failure.localOnly }
        let name = url.lastPathComponent
        let lower = name.lowercased()
        let parts = lower.split { ".-_ ".contains($0) }
        guard !url.pathComponents.contains(where: { $0.hasPrefix(".") }),
              !parts.contains(where: { sensitive.contains(String($0)) }) else { throw Failure.protected }
        guard name.rangeOfCharacter(from: .controlCharacters) == nil,
              extensions.contains(url.pathExtension.lowercased()) ||
              ["readme", "license", "changelog", "notice", "authors", "makefile", "dockerfile"].contains(lower)
        else { throw Failure.unsupported }

        // Check the data fork is local and bounded before opening it for reading.
        let path = original.hasPrefix("/tmp/") || original.hasPrefix("/var/") ? "/private" + original : original
        let flags = O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK
        let metadata = open(path, O_EVTONLY | flags)
        guard metadata >= 0 else { throw Failure.unavailable }
        defer { close(metadata) }
        var info = stat()
        var volume = statfs()
        guard fstat(metadata, &info) == 0, fstatfs(metadata, &volume) == 0 else { throw Failure.unavailable }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw Failure.unsupported }
        guard info.st_flags & UInt32(UF_HIDDEN) == 0 else { throw Failure.protected }
        guard volume.f_flags & UInt32(MNT_LOCAL) != 0, info.st_flags & UInt32(SF_DATALESS) == 0
        else { throw Failure.localOnly }
        guard info.st_size > 0 else { throw Failure.empty }
        guard info.st_size <= 65_536 else { throw Failure.tooLarge }

        try Task.checkCancellation()
        let fd = open(path, O_RDONLY | flags)
        guard fd >= 0 else { throw Failure.unavailable }
        defer { close(fd) }
        guard sameRevision(fd, as: info) else { throw Failure.changed }
        let reader = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let bytes = try? reader.read(upToCount: Int(info.st_size)) else { throw Failure.unavailable }
        try Task.checkCancellation()
        // Reopen by name to catch an atomic replacement during the read.
        let final = open(path, O_EVTONLY | flags)
        guard final >= 0 else { throw Failure.changed }
        defer { close(final) }
        guard bytes.count == info.st_size, sameRevision(final, as: info) else { throw Failure.changed }

        let body = bytes.dropFirst(bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0)
        guard !body.contains(where: { $0 == 127 || ($0 < 32 && ![9, 10, 12, 13].contains($0)) }),
              let text = String(data: body, encoding: .utf8) else { throw Failure.unsupported }
        guard text.contains(where: { !$0.isWhitespace }) else { throw Failure.empty }
        if text.contains("-----BEGIN ") && text.contains("PRIVATE KEY-----") { throw Failure.protected }
        try Task.checkCancellation()
        return Self(name: name, text: text)
    }

    private static func sameRevision(_ fd: Int32, as before: stat) -> Bool {
        var now = stat()
        return fstat(fd, &now) == 0 && now.st_dev == before.st_dev && now.st_ino == before.st_ino &&
            now.st_size == before.st_size && now.st_nlink == 1 && now.st_flags == before.st_flags &&
            now.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec &&
            now.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec &&
            now.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec &&
            now.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec
    }
}
