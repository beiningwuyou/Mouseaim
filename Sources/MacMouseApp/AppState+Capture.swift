import AppKit
import MacMouseCore

extension AppState {
    func checkForInterruptedRecordings() {
        guard monitorRuntime else { return }
        recorder.checkRecovery(in: archive.directory(.movies), interactive: false)
    }

    func recoverRecordings() {
        guard monitorRuntime else { return }
        recorder.checkRecovery(in: archive.directory(.movies), interactive: true)
    }

    func requestCaptureTermination() -> NSApplication.TerminateReply {
        guard !recorder.isRecovering else {
            notice.show("正在恢复录屏，请完成后再退出。")
            return .terminateCancel
        }
        guard recorder.isRecording || !screenshotPins.draftIDs.isEmpty else { return .terminateNow }
        let finish = {
            Task { @MainActor in
                let allowed = await self.confirmDraftsBeforeQuit()
                NSApp.reply(toApplicationShouldTerminate: allowed && !self.recorder.isRecording)
            }
        }
        // The quit dialog must not end up in the video. Stop and publish
        // any recording first, then bring private drafts back into view.
        if recorder.isRecording {
            afterRecording = { _ = finish() }
            recorder.stop()
        } else {
            _ = finish()
        }
        return .terminateLater
    }

    private func confirmDraftsBeforeQuit() async -> Bool {
        await screenshotPins.waitForDraftSaves()
        let drafts = screenshotPins.draftIDs
        guard !drafts.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = "还有 \(drafts.count) 张截图未存档"
        alert.informativeText = "保存会将当前编辑结果写入「图片」存档，不会复制到剪贴板。丢弃后无法恢复这些截图。"
        alert.addButton(withTitle: "返回编辑")
        alert.addButton(withTitle: "保存并退出")
        alert.addButton(withTitle: "丢弃并退出").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertSecondButtonReturn:
            if await screenshotPins.saveDraftsForQuit(drafts) { return true }
            notice.show("仍有截图未存档。请检查存档位置和可用空间，或返回编辑后重试。")
        case .alertThirdButtonReturn:
            return screenshotPins.draftIDs == drafts
        default:
            break
        }
        screenshotPins.returnToDrafts()
        return false
    }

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
        screenshotPins.onCountChanged = { [weak self] in
            self?.onStatusChanged?()
        }
        clipboardHistory.onArchiveText = { [weak self] text in
            guard let self, self.config.preferences.enabled, self.config.preferences.clipboardHistoryEnabled else { return }
            self.archive.saveText(text)
        }
        clipboardHistory.onPin = { [weak screenshotPins] image, id in
            screenshotPins?.pin(image, id: id, at: NSEvent.mouseLocation)
        }

        let capture = eventTapController.regionCapture
        screenshotPins.onReviewedScreenshot = { [weak capture] image, copied, batch in
            capture?.offerReviewedScreenshot(image, copied: copied, batch: batch) == true
        }
        capture.requiresScreenshotReview = { [archive] in archive.behavior == .review }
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
        recorder.recoveryRegistry = configStore.baseDirectory.appendingPathComponent("RecordingRecovery", isDirectory: true)
        recorder.resolveDirectory = { [archive] in try archive.recordingDirectory() }
        eventTapController.containsRecordingBar = { [weak recorder] in recorder?.containsBar($0) == true }
        eventTapController.regionCapture.onRecord = { [weak self] area in
            guard let self else { return }
            guard !self.recorder.isRecording else {
                self.notice.show("正在录屏。请先点菜单栏的停止按钮。")
                return
            }
            self.recorder.start(in: area, profile: self.archive.recordingProfile)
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
            let capture = self.eventTapController.regionCapture
            return capture.offerRecording(
                area, copied: copied,
                open: { [weak self] in self?.recorder.open(url) },
                gif: { [weak self] in self?.recorder.exportGIF(url) },
                copy: { [weak self] in self?.recorder.copyRecording(url) },
                add: self.basketAvailable ? capture.recordingBasketAction(for: url) : nil
            )
        }
    }
}
