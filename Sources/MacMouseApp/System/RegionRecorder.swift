import AppKit
import AVFoundation
import CoreGraphics
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Accepts CGEvent.location coordinates (global screen points, origin at top left).
@MainActor
final class RegionRecorder {
    var onChange: (() -> Void)?
    var onFeedback: ((String) -> Void)?
    var onSaved: ((URL, CGRect, Bool) -> Bool)?
    var resolveDirectory: (() throws -> URL)?
    private(set) var lastRecording: URL?
    let controls = RecordingControls()
    private let overlay = RecordingOverlay()
    private var converting = false
    // Keep the stop control available through startup and file finalization.
    var isRecording: Bool { stopSession != nil }

    private let directory: URL
    private let includingWindow: CGWindowID?
    private let pasteboard: NSPasteboard
    private var stopSession: (() -> Void)?

    init(directory: URL? = nil, includingWindow: CGWindowID? = nil, pasteboard: NSPasteboard = .general) {
        self.directory = directory ?? .downloadsDirectory
        self.includingWindow = includingWindow
        self.pasteboard = pasteboard
    }

    func containsBar(_ point: CGPoint) -> Bool {
        overlay.containsBar(RegionCapture.appKitPoint(point))
    }

    func start(in area: CGRect) {
        guard !isRecording else { return }
        guard #available(macOS 15.0, *) else {
            onFeedback?("录屏需要 macOS 15 或更高版本。")
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            onFeedback?("请在「隐私与安全 → 录屏与系统录音」允许 Mouseaim 录屏。")
            return
        }
        guard !area.isInfinite, !area.isEmpty, area.width >= 16, area.height >= 16 else {
            onFeedback?("录屏区域过小，请重新框选。")
            return
        }
        // Resolve the target before dismissing animations or asynchronous enumeration.
        guard let primary = NSScreen.screens.first,
              let screen = NSScreen.screens.first(where: {
                  guard let id = $0.deviceDescription[.init("NSScreenNumber")] as? NSNumber else { return false }
                  return CGDisplayBounds(id.uint32Value).contains(area)
              }), let displayID = (screen.deviceDescription[.init("NSScreenNumber")] as? NSNumber)?.uint32Value else {
            onFeedback?("请在同一块显示器内录屏。")
            return
        }
        let destination: URL
        do { destination = try resolveDirectory?() ?? directory }
        catch { onFeedback?("无法打开录屏存档，请在「屏幕录制」中检查存档位置和权限。"); return }
        controls.showsMove = area.size != CGDisplayBounds(displayID).size
        controls.set(.preparing)
        if includingWindow == nil {
            let rect = CGRect(x: area.minX, y: primary.frame.maxY - area.maxY, width: area.width, height: area.height)
            overlay.show(area: rect, screen: screen, controls: controls)
        }
        let session = RecordingSession(controls: controls, overlay: overlay, area: area,
                                       displayID: displayID) { [weak self] file, finalArea, message in
            guard let self else { return }
            overlay.dismiss()
            stopSession = nil
            controls.stop = nil
            controls.togglePause = nil
            controls.discard = nil
            controls.beginMove = nil
            controls.moveBy = nil
            controls.endMove = nil
            if let file {
                lastRecording = file
                // A file reference matches Finder's paste format and keeps movie
                // bytes out of both the pasteboard and clipboard history.
                pasteboard.clearContents()
                let copied = pasteboard.writeObjects([file as NSURL])
                if onSaved?(file, finalArea, copied) != true {
                    onFeedback?(copied
                        ? "\(message)并复制，可从菜单栏打开。"
                        : "\(message)，未能复制。可从菜单栏在访达中显示。")
                }
            } else {
                onFeedback?(message)
            }
            onChange?()
        }
        stopSession = session.stop
        session.onMoveFailure = { [weak self] in
            self?.onFeedback?("无法切换录屏区域，已停止录制，正在保存已有画面。")
        }
        controls.togglePause = { [weak session] in session?.togglePause() }
        controls.stop = { [weak session] in session?.stop() }
        controls.discard = { [weak session] in session?.discard() }
        controls.beginMove = { [weak session] in session?.beginMove() ?? false }
        controls.moveBy = { [weak session] in session?.moveBy($0) }
        controls.endMove = { [weak session] in session?.endMove(cancelled: $0) }
        session.begin(directory: destination, includingWindow: includingWindow)
        onChange?()
    }

    func stop() {
        stopSession?()
    }

    func open(_ movie: URL) {
        guard movie.pathExtension == "mp4", FileManager.default.isReadableFile(atPath: movie.path),
              NSWorkspace.shared.open(movie) else {
            onFeedback?("无法打开录屏，请检查视频文件是否仍在原位。")
            return
        }
    }

    func chooseRecordingForGIF(in directory: URL) {
        let panel = NSOpenPanel()
        panel.title = "选择要转为 GIF 的录屏"
        panel.prompt = "转为 GIF"
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.directoryURL = directory
        if panel.runModal() == .OK, let movie = panel.url { exportGIF(movie) }
    }

    func exportGIF(_ movie: URL) {
        guard !converting else { onFeedback?("已有录屏正在转为 GIF。"); return }
        converting = true
        onFeedback?("正在转为 GIF，完成后会在访达中显示。")
        Task {
            defer { converting = false }
            do {
                let file = try await RecordingMedia.exportGIF(movie)
                if !isRecording { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                else { onFeedback?("GIF 已保存到原视频旁。") }
            } catch {
                onFeedback?("无法生成 GIF。请检查视频文件和存档目录。")
            }
        }
    }
}

/// The pointer delta is measured in AppKit points (y up). The capture rect
/// stays in global display coordinates (y down) until setting sourceRect.
struct RecordingMove {
    let origin: CGRect
    let bounds: CGRect
    let resume: Bool
    private(set) var target: CGRect
    private(set) var released = false

    init(area: CGRect, bounds: CGRect, resume: Bool) {
        origin = area
        target = area
        self.bounds = bounds
        self.resume = resume
    }

    mutating func update(_ delta: CGSize) {
        guard !released, delta.width.isFinite, delta.height.isFinite else { return }
        target.origin.x = min(bounds.maxX - origin.width, max(bounds.minX, origin.minX + delta.width.rounded()))
        target.origin.y = min(bounds.maxY - origin.height, max(bounds.minY, origin.minY - delta.height.rounded()))
    }

    mutating func release(cancelled: Bool) {
        guard !released else { return }
        released = true
        if cancelled { target = origin }
    }
}

/// One delegate per recording keeps late callbacks away from the next file.
@available(macOS 15.0, *)
@MainActor
private final class RecordingSession: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    var onMoveFailure: (() -> Void)?
    private enum State { case preparing, starting, running, pausing, paused, updating, stopping, exporting, finished }
    private var state = State.preparing
    private var stopRequested = false
    private var discarding = false
    private let controls: RecordingControls
    private let overlay: RecordingOverlay
    private var files: RecordingFiles?
    private var parts: [URL] = []
    private var timeout: Task<Void, Never>?
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private let displayID: CGDirectDisplayID
    private let displayBounds: CGRect
    private var allowedBounds: CGRect
    private var area: CGRect
    private var move: RecordingMove?
    private let config = SCStreamConfiguration()
    private let completion: (URL?, CGRect, String) -> Void

    init(controls: RecordingControls, overlay: RecordingOverlay, area: CGRect, displayID: CGDirectDisplayID,
         completion: @escaping (URL?, CGRect, String) -> Void) {
        self.controls = controls
        self.overlay = overlay
        self.area = area
        self.displayID = displayID
        displayBounds = CGDisplayBounds(displayID)
        allowedBounds = displayBounds
        self.completion = completion
    }

    func begin(directory: URL, includingWindow: CGWindowID?) {
        Task {
            do {
                // Keep the departing quick panel or region picker out of the first frame.
                try await Task.sleep(for: .milliseconds(160))
                guard state == .preparing else { return }
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard state == .preparing else { return }
                guard let display = content.displays.first(where: { $0.displayID == self.displayID }),
                      CGDisplayBounds(displayID) == displayBounds, displayBounds.contains(area) else {
                    return finish("显示器已更改，请重新开始录屏。")
                }
                let filter: SCContentFilter
                if let includingWindow {
                    // The isolated test fixture must never fall back to recording the desktop.
                    guard let window = content.windows.first(where: {
                        $0.windowID == includingWindow && $0.owningApplication?.processID == getpid()
                    }), window.frame.contains(area) else {
                        return finish("录屏窗口不可用。")
                    }
                    allowedBounds = displayBounds.intersection(window.frame)
                    filter = SCContentFilter(display: display, including: [window])
                } else {
                    // Exclude only our recording UI. Excluding all MacMouse windows
                    // would expose private content covered by a settings window.
                    let ids = overlay.ids
                    let excluded = content.windows.filter { ids.contains($0.windowID) }
                    overlay.verifyExclusion(Set(excluded.map(\.windowID)))
                    filter = SCContentFilter(display: display, excludingWindows: excluded)
                }

                config.sourceRect = area.offsetBy(dx: -displayBounds.minX, dy: -displayBounds.minY)
                // Preserve Retina pixels up to the H.264 limit. Never expand the selected bounds.
                let scale = min(CGFloat(filter.pointPixelScale), 4096 / area.width, 2304 / area.height)
                config.width = Int(area.width * scale) / 2 * 2
                config.height = Int(area.height * scale) / 2 * 2
                guard config.width >= 16, config.height >= 16 else {
                    return finish("录屏区域过窄，请重新框选。")
                }
                config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                config.showsCursor = includingWindow == nil
                config.showMouseClicks = false
                config.capturesAudio = false
                config.captureMicrophone = false

                files = try RecordingFiles(directory: directory)
                let capture = SCStream(filter: filter, configuration: config, delegate: self)
                stream = capture
                try attachOutput()
                state = .starting
                try await capture.startCapture()
                guard state == .starting else { return }
                state = .running
                controls.set(.running)
                if stopRequested { stop() }
            } catch {
                if state == .preparing || state == .starting { finish("无法开始录屏。\(error.localizedDescription)") }
            }
        }
    }

    private func attachOutput() throws {
        guard let stream, let files else { throw CocoaError(.fileWriteUnknown) }
        let settings = SCRecordingOutputConfiguration()
        settings.outputURL = files.part(parts.count + 1)
        settings.videoCodecType = .h264
        settings.outputFileType = .mp4
        let writer = SCRecordingOutput(configuration: settings, delegate: self)
        try stream.addRecordingOutput(writer)
        output = writer
    }

    func togglePause() {
        guard move == nil else { return }
        do {
            switch state {
            case .running:
                try pause()
                controls.set(.pausing)
            case .paused:
                try resume()
            default: break
            }
        } catch {
            // Keep every completed part if reattaching the encoder fails.
            finish("无法切换录屏状态。\(error.localizedDescription)")
        }
    }

    private func pause() throws {
        guard let stream, let output else { throw CocoaError(.fileWriteUnknown) }
        try stream.removeRecordingOutput(output)
        state = .pausing
        waitForFile()
    }

    private func resume() throws {
        try attachOutput()
        state = .running
        controls.set(.running)
    }

    func beginMove() -> Bool {
        guard move == nil, state == .running || state == .paused,
              allowedBounds.size != area.size, CGDisplayBounds(displayID) == displayBounds else { return false }
        let running = state == .running
        do {
            if running { try pause() }
        } catch {
            // Do not move the mask while the encoder may still be writing.
            return false
        }
        move = RecordingMove(area: area, bounds: allowedBounds, resume: running)
        overlay.beginMove()
        controls.set(.moving)
        return true
    }

    func moveBy(_ delta: CGSize) {
        guard move?.released == false else { return }
        move?.update(delta)
        if let move { overlay.preview(move) }
    }

    func endMove(cancelled: Bool) {
        guard move?.released == false else { return }
        move?.release(cancelled: cancelled)
        if let move { overlay.preview(move) }
        applyReleasedMove()
    }

    // Release and the final encoded frame can arrive in either order. Never
    // update an SCStream with a writer attached, or record intermediate crops.
    private func applyReleasedMove() {
        guard state == .paused, let move, move.released, let stream else { return }
        self.move = nil
        state = .updating
        Task {
            guard state == .updating else { return }
            do {
                guard CGDisplayBounds(displayID) == displayBounds else { throw CocoaError(.userCancelled) }
                if move.target != area {
                    config.sourceRect = move.target.offsetBy(dx: -displayBounds.minX, dy: -displayBounds.minY)
                    try await stream.updateConfiguration(config)
                    guard state == .updating else { return }
                    area = move.target
                }
                if move.resume {
                    try resume()
                } else {
                    state = .paused
                    controls.set(.paused)
                }
            } catch {
                // A failed switch must not resume at an unconfirmed location.
                guard state == .updating else { return }
                onMoveFailure?()
                save()
            }
        }
    }

    func discard() {
        guard state != .exporting, state != .finished, state != .stopping else { return }
        discarding = true
        stop()
    }

    func stop() {
        move = nil
        switch state {
        case .preparing:
            finish("已取消录屏。")
        case .starting:
            stopRequested = true
            controls.set(.saving)
        case .running, .pausing:
            state = .stopping
            controls.set(.saving)
            waitForFile()
            stream?.stopCapture(completionHandler: nil)
        case .paused, .updating:
            save()
        case .stopping, .exporting, .finished:
            break
        }
    }

    // stopCapture can complete before the encoder's last write. Wait for
    // the recording delegate even when macOS itself stops the stream.
    private func waitForFile() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard let self, state == .stopping || state == .pausing else { return }
            finish("未能确认录屏已保存。")
        }
    }

    private func save() {
        guard state != .exporting, state != .finished else { return }
        move = nil
        guard !discarding, let files, !parts.isEmpty else {
            return finish("已取消录屏。")
        }
        if state != .stopping { stream?.stopCapture(completionHandler: nil) }
        state = .exporting
        controls.set(.saving)
        overlay.dismiss()
        let parts = parts
        Task {
            do {
                let file = try await files.save(parts)
                finish("录屏已存到「\(file.deletingLastPathComponent().lastPathComponent)」", saved: file)
            } catch {
                finish("无法合并或保存录屏。")
            }
        }
    }

    private func finish(_ message: String, saved: URL? = nil) {
        guard state != .finished else { return }
        let shouldStop = state != .exporting && state != .stopping
        state = .finished
        timeout?.cancel()
        if shouldStop { stream?.stopCapture(completionHandler: nil) }
        stream = nil
        output = nil
        var feedback = discarding ? "已删除本次录屏。" : message
        if let files {
            do {
                if let recovery = try files.close(preserve: saved == nil && !discarding) {
                    feedback += " 片段已保留在「\(recovery.lastPathComponent)」。"
                }
            } catch {
                feedback = "请检查视频目录中的 \(files.stage.lastPathComponent)，录屏片段未能清理。"
            }
        }
        completion(saved, area, feedback)
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch state {
            case .paused, .updating: save()
            case .running, .starting, .pausing:
                state = .stopping
                controls.set(.saving)
                waitForFile()
            default: break
            }
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        let id = ObjectIdentifier(recordingOutput)
        Task { @MainActor [weak self] in
            guard let self, let output, ObjectIdentifier(output) == id else { return }
            finish("录屏失败。\(error.localizedDescription)")
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        let id = ObjectIdentifier(recordingOutput)
        Task { @MainActor [weak self] in
            guard let self, let files, let writer = output, ObjectIdentifier(writer) == id else { return }
            timeout?.cancel()
            output = nil
            let part = files.part(parts.count + 1)
            let values = try? part.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if values?.isRegularFile == true, (values?.fileSize ?? 0) > 0 {
                parts.append(part)
            } else if parts.isEmpty {
                return finish("录屏时间太短或文件不可用，请重试。")
            }
            if state == .pausing {
                state = .paused
                if move == nil { controls.set(.paused) }
                else { applyReleasedMove() }
            } else {
                save()
            }
        }
    }
}
