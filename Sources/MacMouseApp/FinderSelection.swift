import Foundation

struct FinderSelection: Sendable {
    enum Source { case live, settings }

    let source: Source
    let files: [URL]
    let directory: URL?

    init(currentDirectory: URL?, selectedFiles: [URL]) {
        source = .live
        files = selectedFiles
        directory = currentDirectory
    }

    init(loadedFiles: [URL], targetDirectory: URL?, overrideURLs: [URL]?) {
        source = .settings
        files = overrideURLs ?? loadedFiles
        directory = Self.existingDirectory(for: overrideURLs?.first)
            ?? targetDirectory ?? files.first?.deletingLastPathComponent()
    }

    var pathTargets: [URL] {
        files.isEmpty ? directory.map { [$0] } ?? [] : files
    }

    var workingDirectory: URL? {
        directory ?? Self.existingDirectory(for: files.first)
    }

    static func existingDirectory(for item: URL?) -> URL? {
        guard let item else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: item.path, isDirectory: &isDirectory) else { return nil }
        return isDirectory.boolValue ? item : item.deletingLastPathComponent()
    }
}
