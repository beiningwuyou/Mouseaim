import AppKit
import ApplicationServices
import MacMouseCore

/// The caller owns the paste interval and must restore even on cancellation.
@MainActor
final class TemporaryTextPaste {
    private enum Failure: LocalizedError {
        case unavailable, changed, write

        var errorDescription: String? {
            switch self {
            case .unavailable: "无法安全暂存当前剪贴板，未替换原文。请复制结果后手动粘贴。"
            case .changed: "剪贴板已变化，未替换原文。请复制结果后手动粘贴。"
            case .write: "无法准备粘贴，未替换原文。请复制结果后手动粘贴。"
            }
        }
    }

    private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static let owner = NSPasteboard.PasteboardType("local.macmouse.app.temporary-text-paste")

    // Only process-local generation numbers are trusted by clipboard history.
    // No clipboard contents, tokens or references to the snapshots are retained here.
    private struct Change {
        let name: NSPasteboard.Name
        let generation: Int
        let restoredFrom: Int?
    }
    private static var recent: [Change] = []

    static func previousChange(for pasteboard: NSPasteboard, change: Int) -> Int? {
        recent.last { $0.name == pasteboard.name && $0.generation == change }?.restoredFrom
    }

    static func isTemporary(_ pasteboard: NSPasteboard, change: Int) -> Bool {
        recent.contains { $0.name == pasteboard.name && $0.generation == change && $0.restoredFrom == nil }
    }

    private func record(_ generation: Int, restoredFrom: Int? = nil) {
        // Multiple replacements may complete between two history polls.
        Self.recent.removeAll { $0.name == pasteboard.name && ($0.restoredFrom == nil || $0.generation == generation) }
        Self.recent.append(Change(name: pasteboard.name, generation: generation, restoredFrom: restoredFrom))
        if Self.recent.count > 8 { Self.recent.removeFirst() }
    }

    private let pasteboard: NSPasteboard
    private let token = UUID().uuidString
    private let text: String
    private let previous: Int
    private let change: Int
    private var saved: [NSPasteboardItem]?

    init(pasteboard: NSPasteboard, text: String) throws {
        guard !text.isEmpty, text.utf8.count <= 256 * 1024, !text.utf8.contains(0) else { throw Failure.write }
        self.pasteboard = pasteboard
        self.text = text
        previous = pasteboard.changeCount
        saved = try Self.snapshot(pasteboard, change: previous)

        let item = NSPasteboardItem()
        guard item.setString(text, forType: .string),
              item.setData(Data(), forType: Self.transient),
              item.setString(token, forType: Self.owner) else { throw Failure.write }
        if #available(macOS 15.4, *), pasteboard.accessBehavior == .ask || pasteboard.accessBehavior == .alwaysDeny {
            throw Failure.unavailable
        }
        guard pasteboard.changeCount == previous else { throw Failure.changed }
        change = pasteboard.prepareForNewContents(with: .currentHostOnly)
        guard pasteboard.changeCount == change, pasteboard.writeObjects([item]), isCurrent else {
            // If the write failed before installing the marker, roll back only our empty board.
            if pasteboard.changeCount == change, pasteboard.pasteboardItems?.isEmpty == true {
                restoreContents()
            }
            throw Failure.write
        }
        record(change)
    }

    var isCurrent: Bool {
        guard saved != nil, pasteboard.changeCount == change,
              let items = pasteboard.pasteboardItems, items.count == 1, let item = items.first,
              item.types.contains(Self.transient), item.string(forType: Self.owner) == token,
              item.string(forType: .string)?.utf8.elementsEqual(text.utf8) == true else { return false }
        return pasteboard.changeCount == change
    }

    func restore() {
        defer { saved = nil }
        guard isCurrent else { return }
        restoreContents()
    }

    private func restoreContents() {
        guard let saved, pasteboard.changeCount == change else { return }
        let restored = pasteboard.prepareForNewContents(with: .currentHostOnly)
        guard pasteboard.changeCount == restored, saved.isEmpty || pasteboard.writeObjects(saved),
              pasteboard.changeCount == restored else { return }
        record(restored, restoredFrom: previous)
    }

    private static func snapshot(_ board: NSPasteboard, change: Int) throws -> [NSPasteboardItem] {
        if #available(macOS 15.4, *), board.accessBehavior == .ask || board.accessBehavior == .alwaysDeny {
            throw Failure.unavailable
        }
        guard let items = board.pasteboardItems, items.count <= ClipboardContent.maxFileCount else {
            throw Failure.unavailable
        }
        // Inspect declarations and published flags before fetching any data.
        // Providers may also supply ordinary representations on demand.
        let name = board.name == .general ? kPasteboardClipboard : board.name.rawValue
        var reference: Pasteboard?
        var count = 0
        guard PasteboardCreate(name as CFString, &reference) == noErr, let reference,
              PasteboardGetItemCount(reference, &count) == noErr, count == items.count else {
            throw Failure.unavailable
        }
        var remainingTypes = 512
        for (index, item) in items.enumerated() {
            var id: PasteboardItemID?
            guard PasteboardGetItemIdentifier(reference, index + 1, &id) == noErr, let id,
                  !item.types.isEmpty, item.types.count <= min(32, remainingTypes) else { throw Failure.unavailable }
            remainingTypes -= item.types.count
            for type in item.types {
                var flags: PasteboardFlavorFlags = []
                guard type != owner, !ClipboardContent.shouldIgnore(type: type.rawValue),
                      !type.rawValue.lowercased().contains("promise"),
                      !item.writingOptions(forType: type, pasteboard: board).contains(.promised),
                      PasteboardGetItemFlavorFlags(reference, id, type.rawValue as CFString, &flags) == noErr,
                      flags.isDisjoint(with: [.promised, .senderOnly, .requestOnly, .notSaved]) else {
                    throw Failure.unavailable
                }
            }
        }

        // Preserve raw representations in source order. Never reopen a file URL,
        // decode an image, or write the original board-bound objects back to AppKit.
        var remaining = ClipboardContent.maxImageBytes
        return try items.map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                guard board.changeCount == change else { throw Failure.changed }
                guard let data = item.data(forType: type), data.count <= remaining,
                      copy.setData(data, forType: type) else { throw Failure.unavailable }
                remaining -= data.count
            }
            return copy
        }
    }
}
