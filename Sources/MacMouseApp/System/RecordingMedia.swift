import AVFoundation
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

    init(directory: URL) throws {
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
    }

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
            return recovery
        }
        try fm.removeItem(at: stage)
        return nil
    }
}
