import AVFoundation
import Darwin
import ImageIO
import UniformTypeIdentifiers

/// Only completed segments reach the archive. A pause ends one H.264 track
/// and resume creates the next one, so no paused frames enter the movie.
enum RecordingMedia {
    @available(macOS 15, *)
    static func join(_ parts: [URL], to destination: URL) async throws {
        guard !parts.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        if parts.count == 1 {
            try FileManager.default.moveItem(at: parts[0], to: destination)
            return
        }
        let movie = AVMutableComposition()
        guard let video = movie.addMutableTrack(withMediaType: .video,
                                               preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var cursor = CMTime.zero
        for url in parts {
            let asset = AVURLAsset(url: url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let range = try await track.load(.timeRange)
            guard range.duration.isNumeric, range.duration > .zero else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try video.insertTimeRange(range, of: track, at: cursor)
            cursor = cursor + range.duration
        }
        guard let session = AVAssetExportSession(asset: movie, presetName: AVAssetExportPresetPassthrough) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try await session.export(to: destination, as: .mp4)
    }

    /// Use the full duration, sampling long videos more sparsely rather than
    /// truncating them. Bound frame count and total pixels for large displays.
    static func exportGIF(_ movie: URL) async throws -> URL {
        let asset = AVURLAsset(url: movie)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let range = try await track.load(.timeRange)
        let seconds = range.duration.seconds
        guard seconds.isFinite, seconds > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let count = max(2, Int(min(360, ceil(seconds * 10))))
        let interval = seconds / Double(count)
        let edge = min(960, floor(sqrt(90_000_000 / Double(count))))
        let frames = AVAssetImageGenerator(asset: asset)
        frames.appliesPreferredTrackTransform = true
        frames.maximumSize = CGSize(width: edge, height: edge)
        frames.requestedTimeToleranceBefore = .zero
        frames.requestedTimeToleranceAfter = .zero
        let directory = movie.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).gif")
        guard let gif = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.gif.identifier as CFString,
                                                       count, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        CGImageDestinationSetProperties(gif, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)
        for index in 0..<count {
            try Task.checkCancellation()
            let time = range.start + CMTime(seconds: Double(index) * interval, preferredTimescale: 60_000)
            let (image, _) = try await frames.image(at: time)
            // GIF stores hundredths of a second. Distribute rounding across
            // frames to avoid cumulative duration drift.
            let start = (Double(index) * interval * 100).rounded()
            let end = (Double(index + 1) * interval * 100).rounded()
            let delay = max(2, end - start) / 100
            CGImageDestinationAddImage(gif, image, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]
            ] as CFDictionary)
        }
        guard CGImageDestinationFinalize(gif) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        let stem = movie.deletingPathExtension().lastPathComponent
        var result = directory.appendingPathComponent("\(stem).gif")
        var suffix = 2
        while FileManager.default.fileExists(atPath: result.path) {
            result = directory.appendingPathComponent("\(stem) \(suffix).gif")
            suffix += 1
        }
        try FileManager.default.moveItem(at: temporary, to: result)
        return result
    }
}

/// Keep private fragments on the archive volume for atomic publication.
/// A failed write may still have produced a usable clip, even before the
/// first finish callback. Preserve it separately without copying it to users.
struct RecordingFiles: Sendable {
    let stage: URL
    let destination: URL
    private let ticket: RecordingRecovery.Ticket?

    init(directory: URL, registry: URL? = nil) throws {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let stamp = date.string(from: Date())
        let id = UUID().uuidString
        destination = directory.appendingPathComponent("录屏 \(stamp) \(id.prefix(8)).mp4")
        stage = directory.appendingPathComponent(".MacMouse-\(id)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        do {
            if let registry {
                ticket = try RecordingRecovery.Ticket.create(in: registry, stage: stage, destination: destination)
            } else {
                ticket = nil
            }
        } catch {
            try? fm.removeItem(at: stage)
            throw error
        }
    }

    /// Make the discard decision durable before waiting for the last frame.
    func forget() throws { try ticket?.remove() }

    func part(_ index: Int) -> URL { stage.appendingPathComponent("片段 \(index).mp4") }

    @available(macOS 15.0, *)
    func save(_ parts: [URL]) async throws -> URL {
        let assembled = stage.appendingPathComponent("录屏.mp4")
        try await RecordingMedia.join(parts, to: assembled)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: assembled.path)
        try FileManager.default.moveItem(at: assembled, to: destination)
        return destination
    }

    func close(preserve: Bool) throws -> URL? {
        let fm = FileManager.default
        if preserve, try !fm.contentsOfDirectory(atPath: stage.path).isEmpty {
            let recovery = destination.deletingPathExtension().appendingPathExtension("片段")
            try fm.moveItem(at: stage, to: recovery)
            try forget()
            return recovery
        }
        try fm.removeItem(at: stage)
        try forget()
        return nil
    }
}

/// A recording owns an exclusive ticket until closed. Only a crashed process
/// leaves an unlocked ticket. Never infer ownership from a movie name alone.
struct RecordingRecovery: Sendable {
    let stage: URL
    let parts: [URL]
    private let stageIdentity: String
    private let ticket: Ticket

    struct Ticket: Sendable {
        let url: URL
        let handle: FileHandle
        private static let prefix = ".MacMouse-"

        fileprivate static func identity(_ stage: URL) -> String? {
            var info = stat()
            guard lstat(stage.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { return nil }
            return [stage.lastPathComponent, String(info.st_dev), String(info.st_ino),
                    String(info.st_birthtimespec.tv_sec), String(info.st_birthtimespec.tv_nsec)]
                .joined(separator: "|")
        }

        static func create(in registry: URL, stage: URL, destination: URL) throws -> Ticket {
            try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            guard let identity = identity(stage) else { throw CocoaError(.fileWriteNoPermission) }
            let url = registry.appendingPathComponent(stage.lastPathComponent + ".active")
            let ticket = try lock(url, create: true)
            do {
                try ticket.handle.write(contentsOf: Data((identity + "\n" + destination.lastPathComponent).utf8))
                try ticket.handle.synchronize()
                return ticket
            } catch {
                try? ticket.remove()
                throw error
            }
        }

        private static func lock(_ url: URL, create: Bool) throws -> Ticket {
            let flags = O_RDWR | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW | (create ? O_CREAT | O_EXCL : 0)
            let fd = open(url.path, flags, 0o600)
            guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == getuid(), info.st_nlink == 1, info.st_size <= 512,
                  flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileReadNoPermission) }
            return Ticket(url: url, handle: handle)
        }

        func remove() throws {
            var held = stat(), current = stat()
            if lstat(url.path, &current) != 0, errno == ENOENT { return }
            guard fstat(handle.fileDescriptor, &held) == 0, held.st_ino == current.st_ino,
                  held.st_dev == current.st_dev else {
                throw CocoaError(.fileWriteNoPermission)
            }
            if unlink(url.path) != 0 {
                // If directory permissions changed, invalidate our open ticket
                // in place. A discarded recording must never become eligible.
                try handle.truncate(atOffset: 0)
                try handle.synchronize()
            }
        }

        static func claim(_ url: URL, in directory: URL) -> RecordingRecovery? {
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "active", name.hasPrefix(prefix),
                  let uuid = UUID(uuidString: String(name.dropFirst(prefix.count))),
                  prefix + uuid.uuidString == name, let ticket = try? lock(url, create: false) else { return nil }
            let stage = directory.appendingPathComponent(name, isDirectory: true)
            guard let identity = identity(stage), let data = try? ticket.handle.read(upToCount: 513),
                  let contents = String(data: data, encoding: .utf8) else { return nil }
            let lines = contents.components(separatedBy: "\n")
            guard lines.count == 2, lines[0] == identity,
                  lines[1].hasSuffix(" \(uuid.uuidString.prefix(8)).mp4"), !lines[1].contains("/"),
                  !FileManager.default.fileExists(atPath: directory.appendingPathComponent(lines[1]).path),
                  let parts = fragments(in: stage) else { return nil }
            return RecordingRecovery(stage: stage, parts: parts, stageIdentity: identity, ticket: ticket)
        }
    }

    private static func fragments(in stage: URL) -> [URL]? {
        guard let files = try? FileManager.default.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)
        else { return nil }
        var parts: [(Int, URL)] = []
        for url in files {
            let name = url.lastPathComponent
            let number: Int
            if name == "录屏.mp4" {
                number = 0
            } else {
                guard let index = Int(name.dropFirst(3).dropLast(4)), index > 0,
                      name == "片段 \(index).mp4" else { return nil }
                number = index
            }
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == getuid(), info.st_nlink == 1 else { return nil }
            if info.st_size > 0 { parts.append((number, url)) }
        }
        return parts.isEmpty ? nil : parts.sorted { $0.0 < $1.0 }.map(\.1)
    }

    static func find(in directory: URL, registry: URL) -> [Self] {
        let fm = FileManager.default
        // No ticket means no need to even visit the user's Documents folder.
        guard let tickets = try? fm.contentsOfDirectory(at: registry, includingPropertiesForKeys: nil),
              !tickets.isEmpty else { return [] }
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return [] }
        return tickets.compactMap { Ticket.claim($0, in: directory) }
    }

    /// Make the originals discoverable even if the last MP4 is incomplete.
    /// Only the additional, validated export can appear as a managed recording.
    @available(macOS 15.0, *)
    func restore() async throws -> URL? {
        guard Ticket.identity(stage) == stageIdentity, Self.fragments(in: stage) == parts else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let fm = FileManager.default
        let parent = stage.deletingLastPathComponent()
        let base = "恢复录屏 " + stage.lastPathComponent.suffix(12)
        let folder = parent.appendingPathComponent(base + ".片段", isDirectory: true)
        try fm.moveItem(at: stage, to: folder)
        try ticket.remove()
        var playable: [URL] = []
        for source in parts {
            let item = folder.appendingPathComponent(source.lastPathComponent)
            guard let track = try? await AVURLAsset(url: item).loadTracks(withMediaType: .video).first,
                  let duration = try? await track.load(.timeRange).duration, duration.isNumeric,
                  duration > .zero else { continue }
            playable.append(item)
            if item.lastPathComponent == "录屏.mp4" { break }
        }
        guard !playable.isEmpty else { return nil }
        let output = parent.appendingPathComponent(base + ".mp4")
        let working = folder.appendingPathComponent(".\(UUID()).mp4")
        defer { try? fm.removeItem(at: working) }
        if playable.count == 1 {
            try fm.copyItem(at: playable[0], to: working)
        } else {
            try await RecordingMedia.join(playable, to: working)
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: working.path)
        try fm.moveItem(at: working, to: output)
        ArchiveOwnership.mark(output)
        return output
    }
}
