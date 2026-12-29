import Foundation
import MacMouseCore

extension AppState {
    var basketAvailable: Bool { config.preferences.enabled && config.preferences.fileBasketEnabled }

    func wireBasket() {
        eventTapController.pinsAtPoint = { [weak screenshotPins] in screenshotPins?.pinsAtPoint($0, window: $1) }
        fileBasket.onFeedback = { [weak self] message in self?.notice.show(message, nearPointer: true) }
        fileBasket.onClear = { [weak self] in
            guard let self else { return }
            self.basketReads.cancelAll(in: self.fileBasket)
        }
        fileBasket.onTextCopied = { [weak clipboardHistory] text, change in
            clipboardHistory?.recordBasketText(text, change: change)
        }
        eventTapController.containsBasket = { [weak fileBasket] in fileBasket?.contains($0) == true }
        eventTapController.onBasketCollect = { [weak self] target in
            guard let self, self.basketAvailable else { return }
            self.basketReads.collect(target, for: self)
        }
        fileBasket.onPasteRequest = { [weak self] in
            guard let self, self.basketAvailable else { return }
            if !BasketPaste.sendToFrontApplication(plainText: self.fileBasket.pasteKind == .text) {
                self.notice.show(BasketPaste.manualPaste)
            }
        }
        eventTapController.onBasketDrag = { [weak self] in
            guard let self, self.basketAvailable else { return }
            self.fileBasket.showForDrop()
        }
    }

    func wireTransfers() {
        fileBasket.onTransfer = { [weak self] urls, move in
            self?.destinations.show(sources: urls, mode: move ? .move : .copy)
        }
        clipboardExport.onCopyFiles = { [weak self] urls, directory in
            self?.destinations.show(sources: urls, mode: .copy, destination: directory)
        }
        destinations.onMoved = { [weak self] moved in
            guard let self else { return }
            self.fileBasket.updateAfterMove(moved)
            if self.realSelectedURLs.contains(where: { moved[$0] != nil }) {
                self.loadRealSelection(urls: self.realSelectedURLs.map { moved[$0] ?? $0 })
            }
        }
    }

    func syncBasket() {
        if !basketAvailable { basketReads.cancelAll(in: fileBasket) }
        Self.connectBasketSources(fileBasket, pins: screenshotPins, history: clipboardHistory,
                                  capture: eventTapController.regionCapture, enabled: basketAvailable)
        if !basketAvailable { fileBasket.hide() }
    }

    static func connectBasketSources(_ basket: FileBasketController, pins: ScreenshotPins,
                                     history: ClipboardHistory, capture: RegionCapture, enabled: Bool) {
        pins.recentScreenshots.connect(to: enabled ? basket : nil)
        pins.onImageRevision = { [weak basket] id, data in
            basket?.refreshCollectedImage(data, id: id)
        }
        guard enabled else {
            history.onAddToBasket = nil
            capture.onAddToBasket = nil
            capture.onAddRecordingToBasket = nil
            basket.onClipboardImage = nil
            return
        }
        basket.onClipboardImage = { [weak pins, weak history, weak basket] image, stamp in
            guard let basket, let history else { return }
            pins?.addToBasket(image, id: history.imageID(atChange: stamp), in: basket)
        }
        history.onAddToBasket = { [weak pins, weak basket] entry in
            guard let basket else { return }
            switch entry.content {
            case .files(let urls): basket.add(urls)
            case .image(let data, _, _, _):
                pins?.addToBasket(data, id: entry.screenshotID ?? entry.id, in: basket)
            case .text(let text): basket.addText(text)
            }
        }
        capture.onAddToBasket = { [weak pins, weak basket] image, id in
            guard let basket else { return }
            pins?.addToBasket(image, id: id, in: basket)
        }
        capture.onAddRecordingToBasket = { [weak basket] url in basket?.collect([url]) }
    }
}

@MainActor
final class BasketReads {
    private let photos = PhotosBasketSelection()
    private var tasks: [UUID: Task<Void, Never>] = [:]

    private enum Selection {
        case files([URL])
        case web(BrowserBasketSelection.Outcome)
    }

    fileprivate func collect(_ target: BasketRightClick.Target, for state: AppState) {
        let read: () async throws -> Selection
        switch target.source {
        case .pins(let ids):
            state.screenshotPins.collect(ids, in: state.fileBasket)
            return
        case .finder:
            read = { .files(try await FinderBasketSelection.selectedURLs(frontPID: target.pid)) }
        case .photos:
            read = { [photos] in .files(try await photos.selectedURLs(frontPID: target.pid)) }
        case .browser:
            read = { .web(try await BrowserBasketSelection.read(target)) }
        }

        let token = state.fileBasket.beginCollection(showLoading: target.source == .photos)
        tasks[token] = Task { [weak self, weak state] in
            let selection: Selection
            do {
                try Task.checkCancellation()
                selection = try await read()
                if case .files(let urls) = selection, urls.isEmpty, !Task.isCancelled {
                    state?.notice.show("请先选中文件或照片，再收集到中转站。")
                }
            } catch {
                if !Task.isCancelled { state?.notice.show(error.localizedDescription, nearPointer: target.source == .browser) }
                selection = .files([])
            }
            guard let state, !Task.isCancelled else { return }
            self?.tasks[token] = nil
            switch state.basketAvailable ? selection : .files([]) {
            case .files(let urls): state.fileBasket.finishCollection(token, urls: urls)
            case .web(.collected(let content)): state.fileBasket.finishCollection(token, web: content)
            case .web(.opened(let destination)):
                state.fileBasket.finishCollection(token, urls: [])
                state.notice.show(destination.rawValue, nearPointer: true)
            }
        }
    }

    fileprivate func cancelAll(in basket: FileBasketController) {
        for (token, task) in tasks {
            task.cancel()
            basket.finishCollection(token, urls: [])
        }
        tasks.removeAll()
    }

    func shutdown(in basket: FileBasketController) {
        cancelAll(in: basket)
        basket.shutdown()
        photos.shutdown()
    }
}
