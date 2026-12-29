import CoreGraphics
import Foundation

/// The offer and the basket may outlive the set they describe. Keep only IDs
/// in their actions, never the original pixels of an editable screenshot.
@MainActor
struct ScreenshotBatchAction {
    struct Item: Identifiable, Equatable, Sendable {
        let id: UUID
        let revision = UUID()
    }

    let items: [Item]
    let thumbnail: (Item, Int) async -> CGImage?
    let addSelected: (Set<UUID>) -> Bool
    let dismiss: () -> Void

    var count: Int { items.count }
    var title: String { "加入最近 \(count) 张截图" }
    func add() { _ = addSelected(Set(items.map(\.id))) }
}

@MainActor
final class ScreenshotBatch {
    private weak var basket: FileBasketController?
    private let canCollect: (UUID) -> Bool
    private let byteLimit: Int
    private let countLimit: Int
    private let interval: Duration
    private var expiry: Task<Void, Never>?
    private var deadline: ContinuousClock.Instant?
    private typealias Item = ScreenshotBatchAction.Item
    private var images: [(item: Item, png: Data)] = []
    private var ids: [UUID] { images.map(\.item.id) }

    init(countLimit: Int = 30, byteLimit: Int = 96 * 1024 * 1024, interval: Duration = .seconds(300),
         canCollect: @escaping (UUID) -> Bool) {
        self.countLimit = countLimit
        self.byteLimit = byteLimit
        self.interval = interval
        self.canCollect = canCollect
    }

    func connect(to basket: FileBasketController?) {
        guard self.basket !== basket else { return }
        clear()
        self.basket?.onImageAdded = nil
        self.basket = basket
        // Removes individual shots added from history or pins as well. Keep
        // failed writes available for retry until this group expires.
        basket?.onImageAdded = { [weak self] id in self?.revise(id, png: nil) }
    }

    @discardableResult
    func append(_ id: UUID, png: Data) -> ScreenshotBatchAction? {
        guard let basket else { return nil }
        if let deadline, deadline <= .now { clear() }
        // A single unusually large screenshot still has its own offer.
        guard png.count <= byteLimit else { return nil }
        images.append((Item(id: id), png))
        trim()
        publish()
        guard images.last?.item.id == id else { return nil }
        expiry?.cancel()
        let end = ContinuousClock.now.advanced(by: interval)
        deadline = end
        expiry = Task { [weak self] in
            do { try await Task.sleep(until: end, clock: .continuous) } catch { return }
            guard self?.deadline == end else { return }
            self?.clear()
        }
        return basket.recentScreenshots
    }

    func revise(_ id: UUID, png: Data?) {
        guard let index = images.firstIndex(where: { $0.item.id == id }) else { return }
        if let png, png.count <= byteLimit {
            images[index] = (Item(id: id), png)
            trim()
        } else {
            images.remove(at: index)
        }
        publish()
    }

    private func trim() {
        var bytes = images.reduce(0) { $0 + $1.png.count }
        while !images.isEmpty && (images.count > countLimit || bytes > byteLimit) {
            bytes -= images.removeFirst().png.count
        }
    }

    private func publish() {
        let shown = ids
        guard !shown.isEmpty else { clear(); return }
        basket?.recentScreenshots = ScreenshotBatchAction(items: images.map(\.item), thumbnail: { [weak self] item, size in
            await self?.thumbnail(item, size: size)
        }, addSelected: { [weak self] selected in
            self?.add(selected, shown: shown) == true
        }, dismiss: { [weak self] in
            guard let self, self.ids == shown else { return }
            self.clear()
        })
    }

    // A mask or discard can arrive while the decoder is running. Never display
    // the old raster in a tile or in the larger preview after that change.
    private func thumbnail(_ item: Item, size: Int) async -> CGImage? {
        guard let deadline, deadline > .now, let png = images.first(where: { $0.item == item })?.png else { return nil }
        let result = await ClipboardThumbnails.shared.thumbnail(png, maxPixelSize: size)
        guard !Task.isCancelled, deadline > .now, images.contains(where: { $0.item == item }) else { return nil }
        return result
    }

    private func add(_ selected: Set<UUID>, shown: [UUID]) -> Bool {
        guard let basket, !selected.isEmpty, selected.isSubset(of: shown) else { return false }
        if let deadline, deadline <= .now { clear() }
        guard ids == shown else {
            basket.onFeedback?("最近截图已变化，请在中转站重新选择。")
            return false
        }
        guard selected.allSatisfy(canCollect) else {
            basket.onFeedback?("请先完成贴图编辑，再加入中转站。")
            return false
        }
        // Click order does not change capture order. Only materialize the chosen files.
        basket.collectScreenshots(images.compactMap { selected.contains($0.item.id) ? ($0.item.id, $0.png) : nil })
        return true
    }

    private func clear() {
        expiry?.cancel()
        expiry = nil
        deadline = nil
        images.removeAll()
        basket?.recentScreenshots = nil
    }

    deinit { expiry?.cancel() }
}
