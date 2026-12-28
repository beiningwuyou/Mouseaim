import AppKit
import MacMouseCore

extension AppState {
    enum CaptureTool: String {
        case snip, record, fullScreenshot, fullRecord, translateArea, pageOCR, translateObject
    }

    func performCapture(_ tool: CaptureTool, origin: QuickActionOrigin?) {
        if (tool == .record || tool == .fullRecord) && recorder.isRecording {
            recorder.stop()
            return
        }
        if tool != .translateObject {
            refreshRuntime()
            guard screenCaptureAllowed else {
                requestScreenCapture()
                return
            }
        }

        notice.hide()
        let capture = eventTapController.regionCapture
        switch tool {
        case .snip: capture.selectWithLeftButton(.copy)
        case .record: capture.selectWithLeftButton(.record)
        case .fullScreenshot: capture.captureDisplayAtPointer(record: false)
        case .fullRecord: capture.captureDisplayAtPointer(record: true)
        case .translateArea: capture.selectWithLeftButton(.translate)
        case .pageOCR: capture.selectWithLeftButton(.ocr)
        case .translateObject: capture.translateObject(at: origin ?? .current)
        }
    }

    func wireCaptures() {
        let feedback: (String) -> Void = { [weak self] in self?.notice.show($0) }
        archive.onError = feedback
        screenshotPins.onFeedback = feedback
        eventTapController.onCaptureFeedback = feedback
        recorder.onFeedback = feedback

        archive.beforeEnablingText = { [weak clipboardHistory] in clipboardHistory?.recordChanges() }
        screenshotPins.onCountChanged = { [weak self] in self?.onStatusChanged?() }
        clipboardHistory.onArchiveText = { [weak self] text in
            guard let self, self.config.preferences.enabled, self.config.preferences.clipboardHistoryEnabled else { return }
            self.archive.saveText(text)
        }
        clipboardHistory.onPin = { [weak screenshotPins] image, id in
            screenshotPins?.pin(image, id: id, at: NSEvent.mouseLocation)
        }

        let capture = eventTapController.regionCapture
        capture.onScreenshot = { [screenshotPins] png, point, stamp in
            screenshotPins.receive(png: png, at: point, stamp: stamp)
        }
        capture.onBeginSelection = { [weak screenshotPins] in screenshotPins?.beginSelection() ?? [] }
        capture.onEndSelection = { [weak screenshotPins] in screenshotPins?.endSelection() }
        capture.containsPin = { [weak screenshotPins] in screenshotPins?.contains($0) == true }
        capture.translation.onOpenAI = { [weak self] text, target, point in
            self?.ai.showTranslation(text, target: target, at: point)
        }
        wireRecording()
    }

    private func wireRecording() {
        recorder.resolveDirectory = { [archive] in try archive.recordingDirectory() }
        eventTapController.containsRecordingBar = { [weak recorder] in recorder?.containsBar($0) == true }
        eventTapController.regionCapture.onRecord = { [weak self] area in
            guard let self else { return }
            guard !self.recorder.isRecording else {
                self.notice.show("正在录屏。请先点菜单栏的停止按钮。")
                return
            }
            self.recorder.start(in: area)
        }
        recorder.onChange = { [weak self] in
            guard let self else { return }
            self.syncRecordingFlag()
            self.screenshotPins.recordingChanged(self.isRecording)
            self.eventTapController.isRecording = self.isRecording
            self.eventTapController.regionCapture.isRecording = self.isRecording
            self.onStatusChanged?()
            guard !self.isRecording else { return }
            let completion = self.afterRecording
            self.afterRecording = nil
            completion?()
        }
        recorder.controls.onChange = { [weak self] in self?.onStatusChanged?() }
        recorder.onSaved = { [weak self] url, area, copied in
            self?.clipboardHistory.recordRecording(url, copied: copied)
            guard let self, self.afterRecording == nil else { return false }
            let add: () -> Void = { [weak self] in
                guard let self, self.basketAvailable else { return }
                self.fileBasket.add([url])
            }
            return self.eventTapController.regionCapture.offerRecording(
                area, copied: copied,
                open: { [weak self] in self?.recorder.open(url) },
                gif: { [weak self] in self?.recorder.exportGIF(url) },
                add: self.basketAvailable ? add : nil
            )
        }
    }
}
