import Combine
import Foundation

/// Per-Mac choices. An exported mouse profile must not expose installed apps
/// or be able to clear an exclusion on import.
@MainActor
final class PrivacyControls: ObservableObject {
    enum Scope: String {
        case clipboard = "privacy.clipboardExclusions"
        case selection = "privacy.selectionExclusions"
    }

    private static let pauseKey = "privacy.pauseUntil"
    private static let retentionKey = "privacy.retentionDays"
    private let defaults: UserDefaults?
    @Published private(set) var clipboardExclusions: Set<String>
    @Published private(set) var selectionExclusions: Set<String>
    @Published private(set) var pausedUntil: Date?
    @Published private(set) var retention: [String: Int]
    private var timer: Task<Void, Never>?
    var onClipboardBoundary: (() -> Void)?

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        clipboardExclusions = Set(defaults?.stringArray(forKey: Scope.clipboard.rawValue) ?? [])
        selectionExclusions = Set(defaults?.stringArray(forKey: Scope.selection.rawValue) ?? [])
        retention = defaults?.dictionary(forKey: Self.retentionKey) as? [String: Int] ?? [:]
        if let date = defaults?.object(forKey: Self.pauseKey) as? Date, date > Date() {
            pausedUntil = date
            scheduleResume(at: date)
        }
    }

    func excluded(_ scope: Scope) -> Set<String> {
        scope == .clipboard ? clipboardExclusions : selectionExclusions
    }

    func setExcluded(_ identifier: String, scope: Scope, enabled: Bool) {
        guard !identifier.isEmpty else { return }
        var list = excluded(scope)
        if enabled { list.insert(identifier) } else { list.remove(identifier) }
        guard list != excluded(scope) else { return }
        if scope == .clipboard {
            onClipboardBoundary?()
            clipboardExclusions = list
        } else {
            selectionExclusions = list
        }
        defaults?.set(list.sorted(), forKey: scope.rawValue)
    }

    func allows(_ scope: Scope, app: String?) -> Bool {
        if scope == .clipboard, pausedUntil != nil { return false }
        let list = excluded(scope)
        guard !list.isEmpty else { return true }
        guard let app, !app.isEmpty else { return false }
        return !list.contains(app)
    }

    func pause(minutes: Int, now: Date = Date()) {
        guard [5, 15, 60].contains(minutes) else { return }
        let date = now.addingTimeInterval(Double(minutes) * 60)
        onClipboardBoundary?()
        pausedUntil = date
        defaults?.set(date, forKey: Self.pauseKey)
        scheduleResume(at: date)
    }

    private func scheduleResume(at date: Date) {
        timer?.cancel()
        timer = Task { [weak self] in
            // Recheck wall time after wake or a clock change.
            while date > Date() {
                do { try await Task.sleep(for: .seconds(max(0, min(30, date.timeIntervalSinceNow)))) }
                catch { return }
                guard self != nil else { return }
            }
            guard !Task.isCancelled, self?.pausedUntil == date else { return }
            self?.resume()
        }
    }

    func resume() {
        guard pausedUntil != nil else { return }
        timer?.cancel()
        timer = nil
        // Never backfill the last copy made while paused.
        onClipboardBoundary?()
        pausedUntil = nil
        defaults?.removeObject(forKey: Self.pauseKey)
    }

    func days(for folder: CaptureArchive.Folder) -> Int {
        retention[folder.rawValue] ?? 0
    }

    func setDays(_ days: Int, for folder: CaptureArchive.Folder) {
        guard [0, 1, 7, 30, 90].contains(days) else { return }
        retention[folder.rawValue] = days
        defaults?.set(retention, forKey: Self.retentionKey)
    }
}
