import AppKit
import MacMouseCore
import SwiftUI
import XCTest
@testable import MacMouseApp

@MainActor
private final class BasketFixture {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let board = NSPasteboard.withUniqueName()
    let basket: FileBasketController

    init() {
        basket = FileBasketController(pasteboard: board, showWindows: false)
        board.clearContents()
        board.setString("unrelated copy", forType: .string)
    }

    func file(_ name: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(name.utf8).write(to: url, options: .withoutOverwriting)
        return url
    }

    func png(gray: CGFloat) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: gray, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        return try RegionCapture.encodePNG(XCTUnwrap(context.makeImage()))
    }

    func finishWrites() async throws {
        for _ in 0..<200 where basket.collecting { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(basket.collecting)
    }

    func finishTextCopy() async throws {
        for _ in 0..<200 where basket.readingText { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(basket.readingText)
    }

    func end() {
        basket.shutdown()
        board.releaseGlobally()
        try? FileManager.default.removeItem(at: root)
    }
}

final class BasketCollectionTests: XCTestCase {
    @MainActor
    func testScreenshotPickerUsesPointerActionsAndLeavesKeyboardEventsAlone() async throws {
        _ = NSApplication.shared
        let f = BasketFixture()
        defer { f.end() }
        let basket = f.basket
        let shots = ScreenshotBatch { _ in true }
        shots.connect(to: basket)
        let first = UUID(), second = UUID()
        shots.append(first, png: try f.png(gray: 0.2))
        shots.append(second, png: try f.png(gray: 0.7))
        basket.add([try f.file("最初的文件.txt")])
        let stamp = f.board.changeCount
        let originalSize = basket.panelSize
        let panel = BasketPanel(contentRect: CGRect(origin: .zero, size: originalSize),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.basket = basket
        func assertPassedThrough(_ code: UInt16, _ text: String = "", command: Bool = false) throws {
            let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
                modifierFlags: command ? .command : [], timestamp: 0, windowNumber: panel.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
            XCTAssertFalse(panel.performKeyEquivalent(with: key))
        }
        basket.showRecentScreenshots()
        let gridSize = basket.panelSize
        XCTAssertGreaterThan(gridSize.width, originalSize.width)
        try assertPassedThrough(0, "a", command: true)
        XCTAssertEqual(basket.screenshotPicker?.selection, [])
        basket.selectAllScreenshots()
        XCTAssertEqual(basket.screenshotPicker?.selection, [first, second])
        XCTAssertTrue(basket.selection.isEmpty)
        try assertPassedThrough(8, "c", command: true)
        try assertPassedThrough(9, "v", command: true)
        XCTAssertEqual(f.board.changeCount, stamp)
        XCTAssertFalse(basket.collecting)
        basket.previewScreenshot(first)
        XCTAssertGreaterThan(basket.panelSize.height, gridSize.height)
        try assertPassedThrough(124)
        XCTAssertEqual(basket.screenshotPicker?.previewID, first)
        basket.stepScreenshotPreview(1)
        XCTAssertEqual(basket.screenshotPicker?.previewID, second)
        try assertPassedThrough(49, " ")
        XCTAssertEqual(basket.screenshotPicker?.selection, [first, second])
        basket.toggleScreenshot(second)
        XCTAssertEqual(basket.screenshotPicker?.selection, [first])
        try assertPassedThrough(53)
        XCTAssertEqual(basket.screenshotPicker?.previewID, second)
        basket.previewScreenshot(nil)
        XCTAssertNil(basket.screenshotPicker?.previewID)
        XCTAssertEqual(basket.panelSize, gridSize)
        try assertPassedThrough(36)
        XCTAssertFalse(basket.collecting)
        basket.addSelectedScreenshots()
        try await f.finishWrites()
        XCTAssertTrue(basket.hasCollectedImage(first))
        XCTAssertFalse(basket.hasCollectedImage(second))
        XCTAssertNil(basket.screenshotPicker)
        XCTAssertEqual(basket.contents.items.count, 2)
        basket.showRecentScreenshots()
        try assertPassedThrough(53)
        XCTAssertNotNil(basket.screenshotPicker)
        basket.cancelScreenshotPicker()
        XCTAssertNil(basket.screenshotPicker)
        XCTAssertEqual(basket.panelSize, BasketGrid.panelSize(for: 2))
        XCTAssertEqual(f.board.changeCount, stamp)
    }

    @MainActor
    func testScreenshotPickerChecksOnlyChosenEditorsAndForgetsUnavailableShots() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let basket = f.basket
        let first = UUID(), editing = UUID(), last = UUID()
        let shots = ScreenshotBatch(countLimit: 2) { $0 != editing }
        shots.connect(to: basket)
        let png = try f.png(gray: 0.4)
        shots.append(first, png: png)
        shots.append(editing, png: png)
        basket.showRecentScreenshots()
        basket.selectAllScreenshots()
        basket.previewScreenshot(first)
        basket.addSelectedScreenshots()
        XCTAssertFalse(basket.collecting)
        XCTAssertEqual(basket.screenshotPicker?.selection, [first, editing])
        shots.append(last, png: png)
        XCTAssertEqual(basket.screenshotPicker?.selection, [editing])
        XCTAssertNil(basket.screenshotPicker?.previewID)
        basket.clearScreenshotSelection()
        basket.toggleScreenshot(last)
        basket.addSelectedScreenshots()
        try await f.finishWrites()
        XCTAssertTrue(basket.hasCollectedImage(last))
        XCTAssertEqual(basket.recentScreenshots?.items.map(\.id), [editing])
        basket.showRecentScreenshots()
        shots.connect(to: nil)
        XCTAssertNil(basket.screenshotPicker)
        XCTAssertNil(basket.recentScreenshots)
    }

    @MainActor
    func testWebSelectionAndVisibleImageKeepGestureOrderAndLeavePasteboardAlone() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let stamp = f.board.changeCount
        let selected = "    选中的文字\n\n仅保留这段原文。\n"
        let image = try f.png(gray: 0.6)
        let first = f.basket.beginCollection()
        let second = f.basket.beginCollection()
        let original = try f.file("项目/文件.pdf")
        f.basket.collect([original])
        f.basket.finishCollection(second, web: .image(image))
        f.basket.finishCollection(first, web: .text(selected))
        try await f.finishWrites()
        let items = f.basket.contents.items
        XCTAssertEqual(items.map(\.url.pathExtension), ["txt", "png", "pdf"])
        XCTAssertEqual(try BasketText.combined([items[0]]), selected)
        XCTAssertEqual(try Data(contentsOf: items[1].url), image)
        XCTAssertNotNil(f.basket.thumbnails[items[1]])
        XCTAssertEqual(f.basket.textPreviews[items[0]], "选中的文字 仅保留这段原文。")
        XCTAssertEqual(f.board.changeCount, stamp)
        f.basket.remove(items[0])
        XCTAssertTrue(f.basket.textPreviews.isEmpty)
        let cancelled = f.basket.beginCollection()
        f.basket.clear()
        f.basket.finishCollection(cancelled, web: .text("已取消"))
        XCTAssertTrue(f.basket.contents.items.isEmpty)
        XCTAssertFalse(f.basket.collecting)
        XCTAssertEqual(f.board.changeCount, stamp)
    }

    func testExpandedPanelPrefersFreeSpaceOnPointerDisplayAndKeepsPointerClear() {
        let bounds = CGRect(x: -1440, y: -300, width: 1440, height: 900)
        let size = CGSize(width: 436, height: 332)
        let point = CGPoint(x: -1200, y: -140)
        let window = CGRect(x: -1440, y: -300, width: 950, height: 900)
        let panel = BasketPlacement.frame(size: size, in: bounds, near: point, avoiding: [window])
        XCTAssertEqual(panel.size, size)
        XCTAssertTrue(bounds.contains(panel))
        XCTAssertFalse(panel.intersects(window))
        XCTAssertFalse(panel.contains(point))
        for pointer in [point, CGPoint(x: -1438, y: -299), CGPoint(x: -2, y: 599)] {
            let covered = BasketPlacement.frame(size: size, in: bounds, near: pointer, avoiding: [bounds])
            XCTAssertTrue(bounds.contains(covered))
            XCTAssertFalse(covered.insetBy(dx: -12, dy: -12).contains(pointer))
        }
    }

    func testCompactBarKeepsPanelTopLeftAndRespectsMovedDisplayEdges() {
        let bounds = CGRect(x: -1440, y: -380, width: 1440, height: 900)
        let expanded = CGRect(x: -920, y: 64, width: 436, height: 332)
        let bar = BasketPlacement.resized(expanded, to: CGSize(width: 410, height: 42), in: bounds)
        XCTAssertEqual(bar.minX, expanded.minX)
        XCTAssertEqual(bar.maxY, expanded.maxY)
        XCTAssertEqual(BasketPlacement.resized(bar, to: expanded.size, in: bounds), expanded)
        let moved = CGRect(x: -410, y: bounds.minY, width: 410, height: 42)
        let restored = BasketPlacement.resized(moved, to: expanded.size, in: bounds)
        XCTAssertTrue(bounds.contains(restored))
        XCTAssertEqual(restored.maxX, bounds.maxX)
        XCTAssertEqual(restored.minY, bounds.minY)
    }

    @MainActor
    func testPanelAdaptsToNumberOfItemsWithoutMovingItsAnchor() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let screen = CGRect(x: -1440, y: -380, width: 1440, height: 900)
        var frame = CGRect(origin: CGPoint(x: -920, y: 64), size: f.basket.panelSize)
        let initial = frame
        let full = BasketGrid.panelSize(for: 8)
        for count in 1...9 {
            f.basket.collect([try f.file("文件\(count).txt")])
            XCTAssertEqual(f.basket.panelSize, BasketGrid.panelSize(for: count))
            if count <= 2 {
                XCTAssertLessThan(f.basket.panelSize.width, full.width)
                XCTAssertLessThan(f.basket.panelSize.height, full.height)
            }
            if count > 4 { XCTAssertEqual(f.basket.panelSize, full) }
            frame = BasketPlacement.resized(frame, to: f.basket.panelSize, in: screen)
            XCTAssertEqual(frame.minX, initial.minX)
            XCTAssertEqual(frame.maxY, initial.maxY)
        }
        while let item = f.basket.contents.items.last {
            let count = f.basket.contents.items.count
            f.basket.remove(item)
            XCTAssertEqual(f.basket.panelSize, BasketGrid.panelSize(for: count - 1))
            frame = BasketPlacement.resized(frame, to: f.basket.panelSize, in: screen)
            guard f.basket.contents.items.count < count else { return XCTFail("Item was not removed.") }
        }
        XCTAssertEqual(frame, initial)
    }

    @MainActor
    func testSelectionLimitsBatchActionsInBasketOrderButExplicitItemRemainsIndependent() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let a = try f.file("项目甲/需求.md"), b = try f.file("其他/图.png"), c = try f.file("项目乙/说明.md")
        let basket = f.basket
        basket.collect([a, b, c])
        XCTAssertEqual(basket.scopeLabel, "全部 3 项")
        let first = try XCTUnwrap(basket.contents.items.first)
        let last = try XCTUnwrap(basket.contents.items.last)
        let middle = try XCTUnwrap(basket.contents.items.first { $0.url == b })
        basket.toggleSelection(last)
        basket.toggleSelection(first)
        XCTAssertEqual(basket.selection, [first.id, last.id])
        XCTAssertEqual(basket.scopeLabel, "已选 2 / 3 项")
        XCTAssertEqual(basket.readyURLs(), [a, c])
        XCTAssertEqual(basket.dragURLs(last), [a, c])
        XCTAssertEqual(basket.dragURLs(middle), [b])
        basket.copyPaths(first)
        XCTAssertEqual(f.board.string(forType: .string), a.path)
        basket.copyNames(middle)
        XCTAssertEqual(f.board.string(forType: .string), b.lastPathComponent)
        XCTAssertEqual(basket.selection, [first.id, last.id])

        basket.copyPaths()
        XCTAssertEqual(ClipboardHistory.readContent(from: f.board), .text("\(a.path)\n\(c.path)"))
        basket.copyNames()
        XCTAssertEqual(f.board.string(forType: .string), "需求.md\n说明.md")
        basket.copyTextContents()
        try await f.finishTextCopy()
        XCTAssertEqual(f.board.string(forType: .string), "--- \(a.path) ---\n项目甲/需求.md\n\n--- \(c.path) ---\n项目乙/说明.md")
        basket.copyAll()
        XCTAssertEqual(ClipboardHistory.readContent(from: f.board), .files([a, c]))
        var transferred: [URL] = []
        basket.onTransfer = { urls, moving in
            XCTAssertFalse(moving)
            transferred = urls
        }
        basket.transfer(move: false)
        XCTAssertEqual(transferred, [a, c])
        basket.selectAll()
        XCTAssertEqual(basket.selection, Set(basket.contents.items.map(\.id)))
        basket.clearSelection()
        XCTAssertTrue(basket.selection.isEmpty)
        XCTAssertEqual(basket.dragURLs(last), [c])
        XCTAssertEqual(basket.readyURLs(), [a, b, c])
    }

    @MainActor
    func testPathModeNeedsFreshCopyAfterChangesAndOnlyExplicitFileCopyOrClearSwitchesMode() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let a = try f.file("first.md"), b = try f.file("second.md"), c = try f.file("third.md")
        let basket = f.basket
        var pastes = 0
        basket.onPasteRequest = { pastes += 1 }
        basket.collect([a, b])
        let first = try XCTUnwrap(basket.contents.items.first)
        let second = try XCTUnwrap(basket.contents.items.last)
        func checkChange(_ change: () -> Void) {
            basket.copyPaths()
            let stamp = f.board.changeCount
            change()
            XCTAssertTrue(basket.pasteLabel.contains("路径"))
            XCTAssertTrue(basket.requiresRecopy)
            basket.pasteAll()
            XCTAssertEqual(pastes, 0)
            XCTAssertEqual(f.board.changeCount, stamp)
            XCTAssertFalse(f.board.types?.contains(.fileURL) ?? true)
        }
        checkChange { basket.collect([c]) }
        checkChange { basket.remove(second) }
        checkChange { basket.toggleSelection(first) }
        checkChange { basket.clearSelection() }
        basket.setSelection([first.id])
        basket.copyPaths()
        XCTAssertFalse(basket.requiresRecopy)
        basket.pasteAll()
        XCTAssertEqual(pastes, 1)
        XCTAssertEqual(ClipboardHistory.readContent(from: f.board), .text(a.path))
        basket.copyAll()
        XCTAssertEqual(basket.pasteLabel, "粘贴文件")
        XCTAssertEqual(ClipboardHistory.readContent(from: f.board), .files([a]))
        basket.copyPaths()
        basket.clear()
        XCTAssertTrue(basket.selection.isEmpty)
        XCTAssertEqual(basket.pasteLabel, "粘贴文件")
    }

    @MainActor
    func testMovingParentFolderKeepsChildSelectionAndInvalidatesOldPaths() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let a = try f.file("旧目录/选中.txt"), b = try f.file("旧目录/未选中.txt")
        let source = a.deletingLastPathComponent()
        let target = source.deletingLastPathComponent().appendingPathComponent("新目录", isDirectory: true)
        let basket = f.basket
        basket.collect([a, b])
        basket.setSelection([a.path])
        basket.copyPaths()
        basket.onPasteRequest = { XCTFail("Do not paste a path captured before a folder move") }
        try FileManager.default.moveItem(at: source, to: target)
        basket.updateAfterMove([source: target])
        let moved = target.appendingPathComponent(a.lastPathComponent)
        XCTAssertEqual(basket.selection, [moved.path])
        XCTAssertEqual(basket.readyURLs(), [moved])
        XCTAssertTrue(basket.pasteLabel.contains("路径"))
        basket.pasteAll()
        basket.copyPaths()
        XCTAssertEqual(f.board.string(forType: .string), moved.path)
    }

    @MainActor
    func testUpdatingImageInPlaceKeepsSelectionAndTemporaryPathWarningFollowsOutput() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let permanent = try f.file("常驻.md")
        let id = UUID(), original = try f.png(gray: 1), masked = try f.png(gray: 0)
        let basket = f.basket
        var feedback: [String] = []
        basket.onFeedback = { feedback.append($0) }
        basket.collect([permanent])
        basket.addImage(original, id: id)
        try await f.finishWrites()
        basket.addImage(original, id: id)
        try await f.finishWrites()
        XCTAssertEqual(basket.contents.items.count, 2)
        let previous = try XCTUnwrap(basket.contents.items.last)
        XCTAssertTrue(basket.isTemporary(previous))
        basket.setSelection([permanent.path])
        feedback.removeAll()
        basket.copyPaths()
        XCTAssertFalse(feedback.contains { $0.contains("临时") })
        basket.setSelection([previous.id])
        basket.copyPaths()
        XCTAssertTrue(feedback.contains { $0.contains("临时") })
        XCTAssertEqual(f.board.string(forType: .string), previous.url.path)
        basket.onPasteRequest = { XCTFail("A path to a previous image revision must not be pasted") }
        basket.refreshCollectedImage(masked, id: id)
        try await f.finishWrites()
        let current = try XCTUnwrap(basket.contents.items.last)
        XCTAssertNotEqual(previous.id, current.id)
        XCTAssertEqual(basket.selection, [current.id])
        XCTAssertTrue(basket.dragURLs(previous).isEmpty)
        XCTAssertEqual(basket.dragURLs(current), [current.url])
        XCTAssertTrue(basket.pasteLabel.contains("路径"))
        basket.pasteAll()
        basket.copyPaths()
        XCTAssertEqual(f.board.string(forType: .string), current.url.path)
        XCTAssertEqual(try Data(contentsOf: current.url), masked)
    }

    @MainActor
    func testCollectionFeedbackWhenResolvedAndRepeatedDoesNotTouchClipboard() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let a = try f.file("甲/同名.md"), b = try f.file("乙/同名.md")
        let basket = f.basket
        let stamp = f.board.changeCount
        var feedback: [String] = []
        basket.onFeedback = { feedback.append($0) }
        let pending = basket.beginCollection()
        XCTAssertFalse(feedback.contains { $0.contains("已收集") })
        basket.finishCollection(pending, urls: [a])
        XCTAssertTrue(feedback.contains { $0.contains("已收集") })
        feedback.removeAll()
        basket.collect([a])
        XCTAssertTrue(feedback.contains { $0.contains("已在") })
        feedback.removeAll()
        basket.collect([b])
        XCTAssertTrue(feedback.contains { $0.contains("已收集") })
        XCTAssertEqual(basket.contents.urls, [a, b])
        XCTAssertEqual(f.board.changeCount, stamp)
    }

    @MainActor
    func testGroupCollectionReportsOnceAfterWritingAndDuplicatePinsKeepTheirPaths() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let images = [(UUID(), try f.png(gray: 0.3)), (UUID(), try f.png(gray: 0.7))]
        var notices: [String] = []
        f.basket.onFeedback = { notices.append($0) }
        f.basket.collectImages(images)
        XCTAssertTrue(notices.isEmpty)
        try await f.finishWrites()
        XCTAssertEqual(notices.count, 1)
        XCTAssertTrue(notices[0].contains("已收集 2 张贴图"))
        f.basket.copyPaths()
        XCTAssertTrue(notices.last?.contains("2 个临时文件") == true)
        let urls = f.basket.contents.urls, stamp = f.board.changeCount
        f.basket.collectImages(images)
        XCTAssertTrue(notices.last?.contains("已在") == true)
        XCTAssertFalse(f.basket.collecting)
        XCTAssertEqual(f.basket.contents.urls, urls)
        XCTAssertEqual(f.board.changeCount, stamp)
        XCTAssertFalse(f.basket.requiresRecopy)
    }

    @MainActor
    func testScreenshotBatchKeepsOrderLatestEditsAndDistinctIDsWithoutRecopying() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let basket = f.basket
        let stamp = f.board.changeCount
        let raw = try f.png(gray: 1), masked = try f.png(gray: 0)
        let first = UUID(), second = UUID(), third = UUID()
        let batch = [(first, raw), (second, raw), (first, raw), (third, raw)]
        var notices: [String] = []
        var added: [UUID] = []
        basket.onFeedback = { notices.append($0) }
        basket.onImageAdded = { added.append($0) }
        basket.collectScreenshots(batch)
        basket.refreshCollectedImage(masked, id: second)
        basket.collectScreenshots(batch)
        XCTAssertTrue(added.isEmpty)
        XCTAssertTrue(notices.isEmpty)
        try await f.finishWrites()
        let urls = basket.contents.urls
        XCTAssertEqual(try urls.map { try Data(contentsOf: $0) }, [raw, masked, raw])
        XCTAssertEqual(added, [first, second, third])
        XCTAssertEqual(notices, ["已收集 3 张截图 · 共 3 项"])

        basket.collectScreenshots(batch)
        XCTAssertFalse(basket.collecting)
        XCTAssertEqual(notices.last, "截图已在中转站中")
        XCTAssertEqual(basket.contents.urls, urls)
        XCTAssertEqual(added, [first, second, third])
        XCTAssertEqual(f.board.changeCount, stamp)
    }

    @MainActor
    func testImageReceiptsExcludeFailedClearedAndUnidentifiedWrites() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let basket = f.basket
        let png = try f.png(gray: 0.5)
        let valid = UUID(), failed = UUID(), pin = UUID(), single = UUID()
        var added: [UUID] = []
        var notices: [String] = []
        basket.onImageAdded = { added.append($0) }
        basket.onFeedback = { notices.append($0) }
        basket.collectScreenshots([(UUID(), png)])
        basket.clear()
        basket.collectScreenshots([(failed, Data()), (valid, png)])
        basket.collectImages([(pin, png)])
        basket.addImage(png, id: single)
        basket.addImage(png)
        try await f.finishWrites()
        XCTAssertFalse(basket.hasCollectedImage(failed))
        XCTAssertEqual(added, [valid, pin, single])
        XCTAssertEqual(basket.contents.items.count, 4)
        XCTAssertEqual(notices, ["已收集 1 张贴图、1 张截图 · 共 4 项"])

        basket.refreshCollectedImage(try f.png(gray: 0.1), id: single)
        try await f.finishWrites()
        XCTAssertEqual(added, [valid, pin, single, single])
    }

    @MainActor
    func testRedactionWarnsAboutPublishedSnapshotAndDoesNotOverwriteUnrelatedCopy() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let id = UUID()
        var notices: [String] = []
        f.basket.onFeedback = { notices.append($0) }
        f.basket.collectImage(try f.png(gray: 1), id: id)
        try await f.finishWrites()
        f.basket.copyAll()
        let old = f.basket.contents.urls
        f.basket.refreshCollectedImage(try f.png(gray: 0.1), id: id)
        try await f.finishWrites()
        XCTAssertTrue(notices.last?.contains("重新复制") == true)
        XCTAssertNotEqual(f.basket.readyURLs(), old)
        f.basket.copyAll()
        notices.removeAll()
        f.board.clearContents()
        f.board.setString("newer copy", forType: .string)
        f.basket.refreshCollectedImage(try f.png(gray: 0.3), id: id)
        try await f.finishWrites()
        XCTAssertTrue(notices.isEmpty)
        XCTAssertEqual(f.board.string(forType: .string), "newer copy")
    }

    @MainActor
    func testSelectedBatchSkipsUnselectedMissingFilesAndCancelsInFlightTextOnSelectionChange() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let a = try f.file("a.txt"), b = try f.file("b.txt"), c = try f.file("c.txt")
        let basket = f.basket
        basket.collect([a, b, c])
        try FileManager.default.removeItem(at: c)
        basket.setSelection([a.path, b.path])
        basket.copyPaths()
        XCTAssertEqual(f.board.string(forType: .string), "\(a.path)\n\(b.path)")
        let stamp = f.board.changeCount
        basket.copyTextContents()
        basket.setSelection([a.path])
        try await f.finishTextCopy()
        XCTAssertEqual(f.board.changeCount, stamp)
        basket.setSelection([a.path, c.path])
        basket.copyPaths()
        XCTAssertTrue(basket.isError)
        XCTAssertEqual(f.board.changeCount, stamp)
    }

    @MainActor
    func testPathsAreLiteralPlainTextInCollectionOrderAndPasteNeverAttachesFiles() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let a = try f.file("目录 甲/同名 #1.md"), b = try f.file("乙/同名 #1.md")
        let folder = a.deletingLastPathComponent()
        f.basket.collect([b, a, folder, b])
        let expected = [b, a, folder].map(\.path).joined(separator: "\n")
        var pastes = 0
        f.basket.onPasteRequest = { pastes += 1 }
        f.basket.copyAll()
        f.basket.copyPaths()
        XCTAssertEqual(f.basket.copiedKind, .paths)
        XCTAssertEqual(f.basket.pasteLabel, "粘贴路径")
        XCTAssertEqual(f.board.pasteboardItems?.count, 1)
        XCTAssertFalse(f.board.types?.contains(.fileURL) ?? true)
        XCTAssertEqual(ClipboardHistory.readContent(from: f.board), .text(expected))
        let stamp = f.board.changeCount
        f.basket.pasteAll()
        XCTAssertEqual(pastes, 1)
        XCTAssertEqual(f.board.changeCount, stamp)
        f.board.clearContents()
        f.board.setString("another app", forType: .string)
        f.basket.pasteAll()
        XCTAssertEqual(pastes, 1)
        XCTAssertTrue(f.basket.isError)
        XCTAssertEqual(f.board.string(forType: .string), "another app")
        f.basket.copyNames()
        XCTAssertEqual(f.board.string(forType: .string), "同名 #1.md\n同名 #1.md\n目录 甲")
        XCTAssertEqual(f.basket.pasteLabel, "粘贴文件名")
        f.basket.copyAll()
        XCTAssertEqual(f.basket.pasteLabel, "粘贴文件")
        XCTAssertEqual(ClipboardHistory.readContent(from: f.board), .files([b, a, folder]))
    }

    @MainActor
    func testRealBasketTileHitTestingReachesNativeMenu() async throws {
        for count in [1, 2, 3, 4, 5] { try await checkTileHitTesting(count: count) }
    }

    @MainActor
    private func checkTileHitTesting(count: Int) async throws {
        let f = BasketFixture()
        defer { f.end() }
        let files = try (1...count).map { try f.file("项目 1/说明\($0).md") }
        let source = try XCTUnwrap(files.last)
        f.basket.onPasteRequest = {}
        f.basket.collect(files)
        _ = NSApplication.shared
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: f.basket.panelSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: FileBasketView(basket: f.basket))
        host.sizingOptions = []
        panel.contentView = host
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        panel.orderBack(nil)
        defer { panel.orderOut(nil); panel.contentView = nil }
        func tile(in view: NSView) -> BasketDragSource? {
            if let tile = view as? BasketDragSource, tile.item?.url == source { return tile }
            for child in view.subviews {
                if let found = tile(in: child) { return found }
            }
            return nil
        }
        for _ in 0..<50 where tile(in: host) == nil { try await Task.sleep(for: .milliseconds(10)) }
        host.layoutSubtreeIfNeeded()
        let view = try XCTUnwrap(tile(in: host))
        XCTAssertEqual(view.item?.url, source)
        XCTAssertGreaterThan(view.bounds.width, 40)
        let center = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let hit = try XCTUnwrap(host.hitTest(host.superview?.convert(center, from: nil) ?? center))
        XCTAssertTrue(hit === view, "Unexpected event recipient \(type(of: hit))")
        func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        XCTAssertNotNil(hit.menu(for: try event(.rightMouseDown, at: center))?.item(withTitle: "复制路径"))
        // Deliver events to this test panel's views directly. No global mouse events.
        for expected in [Set([source.path]), Set<String>()] {
            view.mouseDown(with: try event(.leftMouseDown, at: center))
            view.mouseUp(with: try event(.leftMouseUp, at: center))
            XCTAssertEqual(f.basket.selection, expected)
        }
        // Four points to the left is in the column gap or the left margin.
        let blank = view.convert(NSPoint(x: -4, y: view.bounds.midY), to: nil)
        let recipient = host.hitTest(host.superview?.convert(blank, from: nil) ?? blank)
        let area = try XCTUnwrap(recipient as? BasketMarqueeView, "Grid hit \(String(describing: recipient))")
        let actual = view.convert(view.bounds, to: area)
        let expected = BasketGrid(itemCount: count).frame(count - 1, in: area.bounds.size)
        XCTAssertEqual(actual.origin.x, expected.origin.x, accuracy: 1)
        XCTAssertEqual(actual.origin.y, expected.origin.y, accuracy: 1)
        XCTAssertEqual(actual.width, expected.width, accuracy: 1)
        XCTAssertEqual(actual.height, expected.height, accuracy: 1)
        area.mouseDown(with: try event(.leftMouseDown, at: blank))
        area.mouseDragged(with: try event(.leftMouseDragged, at: center))
        area.mouseUp(with: try event(.leftMouseUp, at: center))
        XCTAssertEqual(f.basket.selection, [source.path])
        area.mouseDown(with: try event(.leftMouseDown, at: blank))
        area.mouseUp(with: try event(.leftMouseUp, at: blank))
        XCTAssertTrue(f.basket.selection.isEmpty)
    }

    @MainActor
    func testTileMenuKeepsOriginalReferenceAndRemovalPreservesSource() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let a = try f.file("文稿/A.md"), b = try f.file("文稿/B.md")
        f.basket.collect([a, b])
        let view = BasketDragSource()
        view.basket = f.basket
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1))
        XCTAssertNil(view.menu(for: event))
        view.item = f.basket.contents.items.last
        let menu = try XCTUnwrap(view.menu(for: event))
        view.item = f.basket.contents.items.first
        XCTAssertEqual(menu.items.filter { $0.action != nil }.map(\.title),
                       ["复制路径", "复制文件名", "在访达中显示", "从中转站移除"])
        func choose(_ label: String) throws {
            let cmd = try XCTUnwrap(menu.item(withTitle: label))
            let action = try XCTUnwrap(cmd.action)
            XCTAssertTrue(NSApplication.shared.sendAction(action, to: cmd.target, from: cmd))
        }
        try choose("复制路径")
        XCTAssertEqual(f.board.string(forType: .string), b.path)
        try choose("复制文件名")
        XCTAssertEqual(f.board.string(forType: .string), "B.md")
        try choose("从中转站移除")
        XCTAssertEqual(f.basket.contents.urls, [a])
        XCTAssertTrue(FileManager.default.fileExists(atPath: b.path))
        try choose("复制路径")
        XCTAssertEqual(f.board.string(forType: .string), "B.md")
    }

    @MainActor
    func testMissingFilesPendingGesturesAndAmbiguousPathsNeverCopyPartialList() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let a = try f.file("a.txt"), b = try f.file("目录\nb.txt")
        f.basket.collect([a])
        let stamp = f.board.changeCount, pending = f.basket.beginCollection()
        f.basket.copyPaths()
        XCTAssertEqual(f.board.changeCount, stamp)
        f.basket.finishCollection(pending, urls: [b])
        f.basket.copyNames()
        XCTAssertTrue(f.basket.isError)
        f.basket.copyPaths()
        XCTAssertTrue(f.basket.isError)
        XCTAssertEqual(f.board.changeCount, stamp)
        try FileManager.default.removeItem(at: b)
        f.basket.copyPaths()
        XCTAssertEqual(f.board.changeCount, stamp)
        f.basket.copyPaths(f.basket.contents.items.first)
        XCTAssertEqual(f.board.string(forType: .string), a.path)
    }

    @MainActor
    func testBasketTextInSessionHistoryWithoutAutomaticDiskArchive() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let history = ClipboardHistory(pasteboard: f.board)
        history.setEnabled(true)
        defer { history.shutdown() }
        var archived: [String] = []
        history.onArchiveText = { archived.append($0) }
        f.basket.onTextCopied = { history.recordBasketText($0, change: $1) }
        let a = try f.file("文稿/说明.md"), b = try f.file("code.swift")
        f.basket.collect([a, b])
        f.basket.copyPaths()
        history.recordChanges()
        XCTAssertEqual(history.buffer.entries.first?.content, .text(a.path + "\n" + b.path))
        f.basket.copyTextContents()
        try await f.finishTextCopy()
        let expected = "--- \(a.path) ---\n文稿/说明.md\n\n--- \(b.path) ---\ncode.swift"
        XCTAssertEqual(f.board.string(forType: .string), expected)
        XCTAssertEqual(f.basket.pasteLabel, "粘贴文本")
        var pasted = false
        f.basket.onPasteRequest = { pasted = true }
        f.basket.pasteAll()
        XCTAssertTrue(pasted)
        XCTAssertFalse(f.board.types?.contains(.fileURL) ?? true)
        history.recordChanges()
        XCTAssertEqual(history.buffer.entries.first?.content, .text(expected))
        XCTAssertTrue(archived.isEmpty)
        f.board.clearContents()
        f.board.setString("normal", forType: .string)
        history.recordChanges()
        XCTAssertEqual(archived, ["normal"])
    }

    @MainActor
    func testTextCopyCannotOverwriteNewerCopyOrReturnAfterClear() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let a = try f.file("a.md"), b = try f.file("image.png")
        try f.png(gray: 0.5).write(to: b)
        f.basket.collect([a, b])
        f.basket.onPasteRequest = { XCTFail("Must not paste files on a failed text operation") }
        f.basket.copyTextContents()
        try await f.finishTextCopy()
        XCTAssertTrue(f.basket.isError)
        f.basket.pasteAll()
        XCTAssertEqual(f.board.string(forType: .string), "unrelated copy")
        f.basket.remove(try XCTUnwrap(f.basket.contents.items.last))
        f.basket.copyTextContents()
        f.board.clearContents()
        f.board.setString("newer", forType: .string)
        try await f.finishTextCopy()
        XCTAssertEqual(f.board.string(forType: .string), "newer")
        f.basket.copyTextContents()
        f.basket.clear()
        await Task.yield()
        XCTAssertFalse(f.basket.readingText)
        XCTAssertEqual(f.board.string(forType: .string), "newer")
    }

    @MainActor
    func testCopiedPinPathLivesUntilShutdownEvenAfterReediting() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let id = UUID(), first = try f.png(gray: 1)
        f.basket.collectImage(first, id: id)
        try await f.finishWrites()
        f.basket.copyPaths()
        let url = URL(fileURLWithPath: try XCTUnwrap(f.board.string(forType: .string)))
        XCTAssertTrue(f.basket.message.contains("临时文件"))
        f.basket.refreshCollectedImage(try f.png(gray: 0), id: id)
        try await f.finishWrites()
        f.basket.copyPaths()
        XCTAssertNotEqual(f.board.string(forType: .string), url.path)
        f.basket.clear()
        XCTAssertEqual(try Data(contentsOf: url), first)
        f.basket.shutdown()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    func testOutOfOrderSelectionKeepsEveryDistinctPathUntilExplicitPaste() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let a = try f.file("目录甲/同名.jpg"), b = try f.file("目录乙/同名.jpg"), c = try f.file("文稿/说明.txt")
        let stamp = f.board.changeCount
        var pastes = 0
        f.basket.onPasteRequest = {
            pastes += 1
            XCTAssertEqual(ClipboardHistory.readContent(from: f.board), .files([a, b, c]))
        }
        f.basket.collect([a])
        let first = f.basket.beginCollection(), second = f.basket.beginCollection()
        f.basket.finishCollection(second, urls: [c])
        f.basket.copyAll()
        f.basket.pasteAll()
        XCTAssertTrue(f.basket.readyURLs().isEmpty)
        XCTAssertEqual(pastes, 0)
        XCTAssertEqual(f.board.changeCount, stamp)
        f.basket.finishCollection(first, urls: [b, a, b])
        f.basket.finishCollection(first, urls: [c])
        XCTAssertEqual(f.basket.readyURLs(), [a, b, c])
        f.basket.hide()
        XCTAssertEqual(f.basket.readyURLs(), [a, b, c])
        XCTAssertEqual(f.board.changeCount, stamp)
        f.basket.copyAll()
        XCTAssertEqual(ClipboardHistory.readContent(from: f.board), .files([a, b, c]))
        XCTAssertEqual(pastes, 0)
        f.basket.pasteAll()
        XCTAssertEqual(pastes, 1)
        f.basket.onPasteRequest = nil
    }

    @MainActor
    func testClearInvalidatesPendingActionsAndMissingFilePreventsPartialPaste() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let a = try f.file("a.txt"), b = try f.file("b.txt")
        let cancelled = f.basket.beginCollection()
        f.basket.collect([b])
        f.basket.clear()
        f.basket.finishCollection(cancelled, urls: [a])
        XCTAssertFalse(f.basket.isBusy)
        XCTAssertTrue(f.basket.contents.items.isEmpty)
        f.basket.collect([a, b])
        f.basket.onPasteRequest = { XCTFail("Missing items must not cause a partial paste") }
        try FileManager.default.removeItem(at: b)
        f.basket.pasteAll()
        XCTAssertTrue(f.basket.isError)
        XCTAssertEqual(f.board.string(forType: .string), "unrelated copy")
        XCTAssertTrue(FileManager.default.fileExists(atPath: a.path))
    }

    @MainActor
    func testUnsharedRevisionsRetireButCopiedURLsSurviveUntilQuit() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let id = UUID(), raw = try f.png(gray: 1), masked = try f.png(gray: 0)
        f.basket.collectImage(raw, id: id)
        try await f.finishWrites()
        let old = try XCTUnwrap(f.basket.contents.urls.first)
        f.basket.refreshCollectedImage(masked, id: id)
        try await f.finishWrites()
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        let current = try XCTUnwrap(f.basket.contents.urls.first)
        f.basket.copyAll()
        f.basket.clear()
        XCTAssertEqual(try Data(contentsOf: current), masked)
        f.basket.shutdown()
        XCTAssertFalse(FileManager.default.fileExists(atPath: current.path))
    }

    @MainActor
    func testMixedPinAndFileOrderFollowsEditsAndRemoval() async throws {
        let f = BasketFixture()
        defer { f.end() }
        let pin = UUID(), raw = try f.png(gray: 1), masked = try f.png(gray: 0)
        let first = try f.file("A/a.txt"), last = try f.file("B/b.txt")
        let request = f.basket.beginCollection()
        f.basket.collectImage(raw, id: pin)
        f.basket.collect([last])
        XCTAssertTrue(f.basket.hasCollectedImage(pin))
        f.basket.refreshCollectedImage(masked, id: pin)
        f.basket.finishCollection(request, urls: [first])
        try await f.finishWrites()
        let urls = f.basket.readyURLs()
        XCTAssertEqual(urls.count, 3)
        XCTAssertEqual(urls.first, first)
        XCTAssertEqual(urls.last, last)
        let attachment = try XCTUnwrap(urls.dropFirst().first)
        let previous = try XCTUnwrap(f.basket.contents.items.dropFirst().first)
        XCTAssertEqual(try Data(contentsOf: attachment), masked)
        f.basket.collectImage(raw, id: pin)
        f.basket.copyAll()
        XCTAssertEqual(f.board.string(forType: .string), "unrelated copy")
        try await f.finishWrites()
        XCTAssertEqual(f.basket.contents.items.count, 3)
        let updated = try XCTUnwrap(f.basket.contents.items.dropFirst().first)
        XCTAssertNotEqual(updated.url, attachment)
        XCTAssertTrue(f.basket.readyURLs(previous).isEmpty)
        XCTAssertEqual(try Data(contentsOf: updated.url), raw)
        XCTAssertEqual(try Data(contentsOf: attachment), masked)
        f.basket.refreshCollectedImage(masked, id: pin)
        f.basket.remove(updated)
        f.basket.refreshCollectedImage(raw, id: pin)
        try await f.finishWrites()
        XCTAssertFalse(f.basket.hasCollectedImage(pin))
        XCTAssertEqual(f.basket.readyURLs(), [first, last])
        f.basket.collectImage(masked, id: pin)
        try await f.finishWrites()
        XCTAssertTrue(f.basket.hasCollectedImage(pin))
        f.basket.refreshCollectedImage(nil, id: pin)
        XCTAssertEqual(f.basket.readyURLs(), [first, last])
        f.basket.clear()
        f.basket.collectImage(masked, id: pin)
        try await f.finishWrites()
        XCTAssertEqual(f.basket.contents.items.count, 1)
    }
}
