import AppKit
import MacMouseCore
import SwiftUI

/// Text is always literal. In particular, a Skill's placeholders remain intact.
struct Phrase: Identifiable, Codable, Equatable {
    var id = UUID()
    var title = ""
    var text = ""
    var category = ""
    var isPinned = false

    var name: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    var preview: String {
        String(text.prefix(160)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func categoryError(_ name: String) -> String? {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if ["全部", "置顶", "未分类"].contains(value) { return "「\(value)」是保留名称，请换一个分类名。" }
        if value.count > 16 || value.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) != nil {
            return "分类名限一行，最多 16 个字。"
        }
        return nil
    }

    var validationError: String? {
        if name.isEmpty { return "请填写名称。" }
        if name.count > 64 || name.rangeOfCharacter(from: .controlCharacters) != nil {
            return "名称限一行，最多 64 个字。"
        }
        if let issue = Self.categoryError(category) { return issue }
        if text.utf8.count > 64 * 1024 { return "正文最多 64 KB。" }
        if text.utf8.contains(0) { return "请移除正文中的空字符。" }
        if !text.contains(where: { !$0.isWhitespace }) { return "请填写正文。" }
        return nil
    }
}

// Older libraries contain only id, title and text. Keep the original array format.
extension Phrase {
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        text = try values.decode(String.self, forKey: .text)
        if values.contains(.category) {
            category = try values.decode(String.self, forKey: .category).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if values.contains(.isPinned) { isPinned = try values.decode(Bool.self, forKey: .isPinned) }
    }
}

/// Separate from history, AI settings and exported configuration. Keep a copy of
/// the last file revision so another instance's edits won't be silently lost.
private struct PhraseStore {
    enum Failure: Error { case changed, tooLarge }
    let url: URL
    private var revision: Data?
    private static let limit = 8 * 1024 * 1024

    init(directory: URL) {
        url = directory.appendingPathComponent("phrases.json")
    }

    private func read() throws -> Data? {
        do {
            let info = try FileManager.default.attributesOfItem(atPath: url.path)
            guard info[.type] as? FileAttributeType == .typeRegular,
                  let bytes = info[.size] as? Int, bytes <= Self.limit else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return try Data(contentsOf: url)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return nil
        }
    }

    mutating func load() throws -> [Phrase] {
        guard let data = try read() else { return [] }
        let phrases = try JSONDecoder().decode([Phrase].self, from: data)
        guard Set(phrases.map(\.id)).count == phrases.count,
              Set(phrases.map { $0.name.lowercased() }).count == phrases.count,
              phrases.allSatisfy({ $0.title == $0.name && $0.validationError == nil }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        revision = data
        return phrases
    }

    mutating func save(_ phrases: [Phrase]) throws {
        let data = try JSONEncoder().encode(phrases)
        guard data.count <= Self.limit else { throw Failure.tooLarge }
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        // Restrict access before writing any content, including the first save.
        let temporary = directory.appendingPathComponent(".\(UUID()).tmp")
        let fd = open(temporary.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard try read() == revision else { throw Failure.changed }
        guard rename(temporary.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        revision = data
    }
}

@MainActor
final class PhraseLibrary: ObservableObject {
    @Published private(set) var items: [Phrase] = []
    @Published private(set) var error: String?
    @Published private(set) var readOnly = false
    // nil shows all categories, the empty string selects uncategorized phrases.
    @Published var selectedCategory: String? {
        didSet {
            selectedID = nil
            if selectedCategory != oldValue { resizePanel() }
        }
    }
    @Published private(set) var selectedID: UUID?
    var onFeedback: ((String) -> Void)?
    private var store: PhraseStore
    private let pasteboard: NSPasteboard
    private var panel: PhrasePanel?
    private var target: BasketPaste.Target?
    private var pendingPaste: Task<Void, Never>?

    init(directory: URL, pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
        store = PhraseStore(directory: directory)
        do { items = try store.load() }
        catch {
            self.error = "无法读取 phrases.json。已保留原文件，请检查后重新启动 Mouseaim。"
            readOnly = true
        }
    }

    var categories: [String] {
        let locale = Locale(identifier: "zh-Hans")
        return Set(items.map(\.category)).subtracting([""]).sorted {
            $0.compare($1, options: [.numeric, .forcedOrdering], locale: locale) == .orderedAscending
        }
    }

    var visibleItems: [Phrase] { matching("", category: selectedCategory) }

    var showsPaletteCategories: Bool {
        guard let first = items.first else { return false }
        return items.contains { $0.category != first.category }
    }

    var paletteLayout: PhrasePaletteLayout {
        PhrasePaletteLayout(count: visibleItems.count, showsCategories: showsPaletteCategories)
    }

    func highlight(_ phrase: Phrase) {
        if selectedID != phrase.id { selectedID = phrase.id }
    }

    private func matchingIndices(_ query: String, category: String?) -> [Int] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.indices.filter { index in
            let item = items[index]
            guard category == nil || category == item.category else { return false }
            return term.isEmpty || item.title.localizedStandardContains(term) ||
                item.category.localizedStandardContains(term) || item.text.localizedStandardContains(term)
        }
    }

    func matching(_ query: String, category: String? = nil) -> [Phrase] {
        let rows = matchingIndices(query, category: category).map { items[$0] }
        // Pinning is a display partition. Unpinning restores the original manual position.
        return rows.filter(\.isPinned) + rows.filter { !$0.isPinned }
    }

    func validationError(for phrase: Phrase) -> String? {
        if let issue = phrase.validationError { return issue }
        if items.contains(where: { $0.id != phrase.id && $0.title.lowercased() == phrase.name.lowercased() }) {
            return "名称已使用。"
        }
        return nil
    }

    @discardableResult func save(_ draft: Phrase) -> Bool {
        guard !readOnly, validationError(for: draft) == nil else { return false }
        var phrase = draft
        phrase.title = draft.name
        phrase.category = draft.category.trimmingCharacters(in: .whitespacesAndNewlines)
        var next = items
        if let index = next.firstIndex(where: { $0.id == phrase.id }) { next[index] = phrase }
        else { next.insert(phrase, at: 0) }
        return commit(next)
    }

    @discardableResult func remove(_ phrase: Phrase) -> Bool {
        guard !readOnly, items.contains(phrase) else { return false }
        return commit(items.filter { $0.id != phrase.id })
    }

    @discardableResult func togglePin(_ phrase: Phrase) -> Bool {
        guard !readOnly, let index = items.firstIndex(of: phrase) else { return false }
        var next = items
        next[index].isPinned.toggle()
        return commit(next, selecting: phrase.id)
    }

    @discardableResult func move(_ phrase: Phrase, to target: Phrase, after: Bool,
                                 category: String? = nil, query: String = "") -> Bool {
        guard !readOnly, phrase.id != target.id, phrase.isPinned == target.isPinned else { return false }
        // Replace only visible slots in this pin group. A hidden row never changes position.
        let slots = matchingIndices(query, category: category).filter { items[$0].isPinned == phrase.isPinned }
        var rows = slots.map { items[$0] }
        guard let from = rows.firstIndex(of: phrase), let to = rows.firstIndex(of: target) else { return false }
        let destination = after ? to + 1 : to
        guard destination != from, destination != from + 1 else { return false }
        rows.move(fromOffsets: IndexSet(integer: from), toOffset: destination)
        var next = items
        for (index, item) in zip(slots, rows) { next[index] = item }
        return commit(next, selecting: phrase.id)
    }

    @discardableResult func renameCategory(_ old: String, to new: String) -> Bool {
        let name = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !readOnly, !old.isEmpty, old != name, Phrase.categoryError(name) == nil,
              items.contains(where: { $0.category == old }) else { return false }
        let follow = selectedCategory == old
        var next = items
        for i in next.indices where next[i].category == old { next[i].category = name }
        guard commit(next) else { return false }
        if follow && !name.isEmpty { selectedCategory = name }
        return true
    }

    private func commit(_ next: [Phrase], selecting id: UUID? = nil) -> Bool {
        do {
            try store.save(next)
            items = next
            if let selectedCategory, !next.contains(where: { $0.category == selectedCategory }) {
                self.selectedCategory = nil
            }
            if let selection = id ?? selectedID {
                selectedID = visibleItems.contains(where: { $0.id == selection }) ? selection : nil
            }
            error = nil
            resizePanel()
            return true
        } catch PhraseStore.Failure.changed {
            error = "常用语文件已更改。为保留原文件，请重新启动 Mouseaim 后再编辑。"
            readOnly = true
        } catch PhraseStore.Failure.tooLarge {
            error = "常用语文件上限为 8 MB，请精简内容后重试。"
        } catch {
            self.error = "常用语未保存。请检查磁盘空间与文件权限。"
        }
        return false
    }

    func show() { show(at: nil) }

    func show(at origin: CGPoint?) {
        dismiss()
        let point = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main else { return }
        target = pasteboard.name == .general ? BasketPaste.capture(at: origin) : nil
        let layout = paletteLayout
        let frame = layout.frame(topLeft: NSPoint(x: point.x - layout.size.width / 2,
                                                   y: point.y + PhrasePaletteLayout.gripHeight / 2),
                                 in: screen.visibleFrame)
        let panel = PhrasePanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.library = self
        panel.title = "常用 Prompt"
        panel.identifier = NSUserInterfaceItemIdentifier("MacMouse.Phrases")
        panel.setAccessibilityIdentifier("MacMouse.Phrases")
        panel.isRestorable = false
        panel.isMovable = true
        panel.isMovableByWindowBackground = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let host = NSHostingView(rootView: PhraseListView(library: self))
        host.sizingOptions = []
        panel.contentView = host
        panel.setFrame(frame, display: false)
        self.panel = panel
        panel.presentPalette(takingFocus: true)
    }

    private func resizePanel() {
        guard let panel, let screen = panel.screen else { return }
        let topLeft = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
        let frame = paletteLayout.frame(topLeft: topLeft, in: screen.visibleFrame)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }

    func dismiss() {
        pendingPaste?.cancel()
        pendingPaste = nil
        target = nil
        panel?.library = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        selectedCategory = nil
    }

    @discardableResult func copy(_ phrase: Phrase, paste: Bool = false) -> Bool {
        guard items.contains(phrase) else { return false }
        let original = target
        do { try AITextBridge(pasteboard: pasteboard).copyResult(phrase.text) }
        catch {
            onFeedback?(error.localizedDescription)
            return false
        }
        let stamp = pasteboard.changeCount
        dismiss()
        guard paste else {
            onFeedback?("已复制常用语")
            return true
        }
        pendingPaste = BasketPaste.afterDismissal(into: original, pasteboard: pasteboard, stamp: stamp,
                                                   plainText: true, feedback: onFeedback)
        return true
    }
}

private final class PhrasePanel: NSPanel {
    weak var library: PhraseLibrary?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func resignKey() {
        super.resignKey()
        library?.dismiss()
    }
}
