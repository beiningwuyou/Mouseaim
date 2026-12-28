import Foundation

public enum RenameRuleKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case sequence = "seq"
    case prefix = "before"
    case suffix = "after"
    case replace = "replace"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .sequence: return "名称 + 序号"
        case .prefix: return "添加前缀"
        case .suffix: return "添加后缀"
        case .replace: return "查找与替换"
        }
    }

    public var baseFieldLabel: String {
        switch self {
        case .sequence: return "名称"
        case .prefix: return "前缀"
        case .suffix: return "后缀"
        case .replace: return "查找"
        }
    }
}

public struct RenameRule: Codable, Equatable, Sendable {
    public var kind: RenameRuleKind
    public var base: String
    public var start: Int
    public var digits: Int
    public var replaceWith: String

    public init(
        kind: RenameRuleKind,
        base: String,
        start: Int = 1,
        digits: Int = 3,
        replaceWith: String = ""
    ) {
        self.kind = kind
        self.base = base
        self.start = start
        self.digits = digits
        self.replaceWith = replaceWith
    }
}

public struct RenamePlanEntry: Equatable, Sendable, Identifiable {
    public var id: String { sourceURL.path }
    public let sourceURL: URL
    public let destinationURL: URL
    public let originalName: String
    public let newName: String

    public init(sourceURL: URL, destinationURL: URL) {
        self.sourceURL = sourceURL
        self.destinationURL = destinationURL
        self.originalName = sourceURL.lastPathComponent
        self.newName = destinationURL.lastPathComponent
    }
}

public enum RenameValidationError: Error, LocalizedError, Equatable, Sendable {
    case emptySelection
    case invalidStartNumber
    case invalidDigits
    case invalidFileName(String)
    case duplicateTargetNames([String])
    case existingDiskConflict([String])
    case noChanges

    public var errorDescription: String? {
        switch self {
        case .emptySelection:
            return "没有可重命名的文件。"
        case .invalidStartNumber:
            return "起始编号应为 0 至 999999 的整数。"
        case .invalidDigits:
            return "编号位数应为 1 至 5。"
        case .invalidFileName(let name):
            return "检查文件名长度和非法字符：\(name)"
        case .duplicateTargetNames(let names):
            return "有重名冲突，请修改规则：\(names.joined(separator: "、"))"
        case .existingDiskConflict(let names):
            return "与目录中已有文件冲突：\(names.joined(separator: "、"))"
        case .noChanges:
            return "文件名没有变化，请调整规则。"
        }
    }
}

public struct RenamePreviewResult: Equatable, Sendable {
    public let entries: [RenamePlanEntry]
    public let validationError: RenameValidationError?

    public var isValid: Bool { validationError == nil }

    public init(entries: [RenamePlanEntry], validationError: RenameValidationError?) {
        self.entries = entries
        self.validationError = validationError
    }
}

public struct RenameTransaction: Codable, Equatable, Sendable {
    public struct Pair: Codable, Equatable, Sendable {
        public let originalPath: String
        public let renamedPath: String

        public init(originalPath: String, renamedPath: String) {
            self.originalPath = originalPath
            self.renamedPath = renamedPath
        }
    }

    public let id: String
    public let timestamp: TimeInterval
    public let pairs: [Pair]

    public init(id: String = UUID().uuidString, timestamp: TimeInterval = Date().timeIntervalSince1970, pairs: [Pair]) {
        self.id = id
        self.timestamp = timestamp
        self.pairs = pairs
    }
}

public enum BatchRenameExecutionError: Error, LocalizedError, Equatable {
    case validationFailed(RenameValidationError)
    case sourceMissing(String)
    case failedAndRolledBack(reason: String, rollbackSucceeded: Bool)
    case undoConflict(String)

    public var errorDescription: String? {
        switch self {
        case .validationFailed(let err):
            return err.localizedDescription
        case .sourceMissing(let name):
            return "源文件已不存在：\(name)"
        case .failedAndRolledBack(let reason, let rollbackSucceeded):
            return rollbackSucceeded
                ? "重命名中断（\(reason)），已安全回滚全部文件。"
                : "重命名中断（\(reason)），部分文件回滚失败，请检查目录。"
        case .undoConflict(let detail):
            return "无法撤销上次重命名：\(detail)"
        }
    }
}

public enum BatchRenameEngine {
    /// Generates a preview plan and checks invalid characters, length, intra-batch duplicates,
    /// and collisions with existing untouched sibling files on disk (while allowing swap/cycle renames).
    public static func preview(
        urls: [URL],
        rule: RenameRule,
        checkDiskConflicts: Bool = true,
        fileManager: FileManager = .default
    ) -> RenamePreviewResult {
        guard !urls.isEmpty else {
            return RenamePreviewResult(entries: [], validationError: .emptySelection)
        }
        if rule.kind == .sequence {
            if rule.start < 0 || rule.start > 999_999 {
                return RenamePreviewResult(entries: [], validationError: .invalidStartNumber)
            }
            if rule.digits < 1 || rule.digits > 5 {
                return RenamePreviewResult(entries: [], validationError: .invalidDigits)
            }
        }

        var entries: [RenamePlanEntry] = []
        entries.reserveCapacity(urls.count)

        for (index, url) in urls.enumerated() {
            let fileName = url.lastPathComponent
            let stem = FinderFileOperations.stem(of: fileName)
            let ext = FinderFileOperations.extensionSuffix(of: fileName)

            let newStem: String
            switch rule.kind {
            case .sequence:
                let numString = String(rule.start + index)
                let padded = numString.count < rule.digits
                    ? String(repeating: "0", count: rule.digits - numString.count) + numString
                    : numString
                newStem = rule.base + padded
            case .prefix:
                newStem = rule.base + stem
            case .suffix:
                newStem = stem + rule.base
            case .replace:
                newStem = rule.base.isEmpty ? stem : stem.replacingOccurrences(of: rule.base, with: rule.replaceWith)
            }

            let newName = newStem + ext
            let destURL = url.deletingLastPathComponent().appendingPathComponent(newName)
            entries.append(RenamePlanEntry(sourceURL: url, destinationURL: destURL))
        }

        // Validate characters and length
        for entry in entries {
            let candidateStem = FinderFileOperations.stem(of: entry.newName)
            let candidate = entry.newName
            if candidateStem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || candidate == "."
                || candidate == ".."
                || candidate.contains("/")
                || candidate.contains(":")
                || candidate.contains("\0")
                || candidate.utf8.count > 240 {
                return RenamePreviewResult(entries: entries, validationError: .invalidFileName(candidate))
            }
        }

        // Check intra-batch normalized case-insensitive duplicates per parent directory
        var seenPerDirectory: [String: Set<String>] = [:]
        var duplicates: [String] = []
        for entry in entries {
            let dirKey = entry.destinationURL.deletingLastPathComponent().standardizedFileURL.path
            let nameKey = entry.newName.precomposedStringWithCanonicalMapping.lowercased()
            var set = seenPerDirectory[dirKey, default: []]
            if set.contains(nameKey) {
                duplicates.append(entry.newName)
            } else {
                set.insert(nameKey)
                seenPerDirectory[dirKey] = set
            }
        }
        if !duplicates.isEmpty {
            return RenamePreviewResult(entries: entries, validationError: .duplicateTargetNames(duplicates))
        }

        // Check if nothing actually changed
        if entries.allSatisfy({ $0.originalName == $0.newName }) {
            return RenamePreviewResult(entries: entries, validationError: .noChanges)
        }

        // Check collisions with existing untouched files on disk (ignoring files participating in the batch so swaps/shifts work)
        if checkDiskConflicts {
            var sourceKeysByDir: [String: Set<String>] = [:]
            for entry in entries {
                let dirKey = entry.sourceURL.deletingLastPathComponent().standardizedFileURL.path
                let srcNameKey = entry.originalName.precomposedStringWithCanonicalMapping.lowercased()
                sourceKeysByDir[dirKey, default: []].insert(srcNameKey)
            }

            var diskContentsCache: [String: Set<String>] = [:]
            var conflicts: [String] = []
            for entry in entries {
                let dirURL = entry.destinationURL.deletingLastPathComponent().standardizedFileURL
                let dirKey = dirURL.path
                let destNameKey = entry.newName.precomposedStringWithCanonicalMapping.lowercased()

                let existingSet: Set<String>
                if let cached = diskContentsCache[dirKey] {
                    existingSet = cached
                } else {
                    let names = (try? fileManager.contentsOfDirectory(atPath: dirKey)) ?? []
                    let normalized = Set(names.map { $0.precomposedStringWithCanonicalMapping.lowercased() })
                    diskContentsCache[dirKey] = normalized
                    existingSet = normalized
                }

                let isPartOfBatch = sourceKeysByDir[dirKey]?.contains(destNameKey) ?? false
                if existingSet.contains(destNameKey) && !isPartOfBatch {
                    conflicts.append(entry.newName)
                }
            }
            if !conflicts.isEmpty {
                return RenamePreviewResult(entries: entries, validationError: .existingDiskConflict(conflicts))
            }
        }

        return RenamePreviewResult(entries: entries, validationError: nil)
    }

    /// Executes a validated batch rename via a two-phase temporary-name protocol.
    /// If any step fails, all moved files are automatically rolled back to their original paths.
    public static func execute(
        urls: [URL],
        rule: RenameRule,
        fileManager: FileManager = .default,
        injectFailureAtPhase2Index: Int? = nil
    ) throws -> RenameTransaction {
        let previewResult = preview(urls: urls, rule: rule, checkDiskConflicts: true, fileManager: fileManager)
        if let err = previewResult.validationError {
            throw BatchRenameExecutionError.validationFailed(err)
        }

        let activeEntries = previewResult.entries.filter { $0.sourceURL.path != $0.destinationURL.path }
        return try executeTwoPhase(
            entries: activeEntries,
            fileManager: fileManager,
            injectFailureAtPhase2Index: injectFailureAtPhase2Index
        )
    }

    /// Safely undoes a previous RenameTransaction using the same two-phase rollback-capable protocol.
    public static func undo(
        transaction: RenameTransaction,
        fileManager: FileManager = .default
    ) throws {
        guard !transaction.pairs.isEmpty else { return }

        var reverseEntries: [RenamePlanEntry] = []
        let participatingPaths = Set(transaction.pairs.map {
            URL(fileURLWithPath: $0.renamedPath).standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
        })

        for pair in transaction.pairs {
            let currentURL = URL(fileURLWithPath: pair.renamedPath)
            let restoreURL = URL(fileURLWithPath: pair.originalPath)
            guard fileManager.fileExists(atPath: currentURL.path) else {
                throw BatchRenameExecutionError.undoConflict("文件「\(currentURL.lastPathComponent)」已被移动或删除。")
            }
            let restoreKey = restoreURL.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
            if fileManager.fileExists(atPath: restoreURL.path) && !participatingPaths.contains(restoreKey) {
                throw BatchRenameExecutionError.undoConflict("原文件名「\(restoreURL.lastPathComponent)」已被其他文件占用。")
            }
            reverseEntries.append(RenamePlanEntry(sourceURL: currentURL, destinationURL: restoreURL))
        }

        _ = try executeTwoPhase(entries: reverseEntries, fileManager: fileManager, injectFailureAtPhase2Index: nil)
    }

    private static func executeTwoPhase(
        entries: [RenamePlanEntry],
        fileManager: FileManager,
        injectFailureAtPhase2Index: Int?
    ) throws -> RenameTransaction {
        for entry in entries {
            guard fileManager.fileExists(atPath: entry.sourceURL.path) else {
                throw BatchRenameExecutionError.sourceMissing(entry.originalName)
            }
        }

        let batchToken = UUID().uuidString.prefix(8)
        var staged: [(entry: RenamePlanEntry, tempURL: URL)] = []
        staged.reserveCapacity(entries.count)

        // Phase 1: move every source -> unique temporary sibling
        for (index, entry) in entries.enumerated() {
            let dir = entry.sourceURL.deletingLastPathComponent()
            let tempName = ".macmouse-rn-\(batchToken)-\(index)-\(UUID().uuidString.prefix(6))"
            let tempURL = dir.appendingPathComponent(tempName)
            do {
                try fileManager.moveItem(at: entry.sourceURL, to: tempURL)
                staged.append((entry, tempURL))
            } catch {
                var rollbackOK = true
                for item in staged.reversed() {
                    do {
                        try fileManager.moveItem(at: item.tempURL, to: item.entry.sourceURL)
                    } catch {
                        rollbackOK = false
                    }
                }
                throw BatchRenameExecutionError.failedAndRolledBack(
                    reason: error.localizedDescription,
                    rollbackSucceeded: rollbackOK
                )
            }
        }

        // Phase 2: move every temporary sibling -> final destination
        var finalizedCount = 0
        for (index, item) in staged.enumerated() {
            do {
                if let injectFailureAtPhase2Index, index == injectFailureAtPhase2Index {
                    throw NSError(
                        domain: "MacMouse.BatchRename",
                        code: 5001,
                        userInfo: [NSLocalizedDescriptionKey: "模拟磁盘写入中断（索引 \(index)）"]
                    )
                }
                try fileManager.moveItem(at: item.tempURL, to: item.entry.destinationURL)
                finalizedCount += 1
            } catch {
                var rollbackOK = true
                // Step A: move already-finalized files back to temp paths first (avoid swap collision)
                var reStagedBackToTemp: [(entry: RenamePlanEntry, tempURL: URL)] = []
                for doneIdx in (0..<finalizedCount).reversed() {
                    let doneItem = staged[doneIdx]
                    do {
                        try fileManager.moveItem(at: doneItem.entry.destinationURL, to: doneItem.tempURL)
                        reStagedBackToTemp.append(doneItem)
                    } catch {
                        rollbackOK = false
                    }
                }
                // Step B: move all temp files (both unfinalized and re-staged) back to original sources
                for remainingIdx in finalizedCount..<staged.count {
                    let rem = staged[remainingIdx]
                    do {
                        try fileManager.moveItem(at: rem.tempURL, to: rem.entry.sourceURL)
                    } catch {
                        rollbackOK = false
                    }
                }
                for doneItem in reStagedBackToTemp {
                    do {
                        try fileManager.moveItem(at: doneItem.tempURL, to: doneItem.entry.sourceURL)
                    } catch {
                        rollbackOK = false
                    }
                }
                throw BatchRenameExecutionError.failedAndRolledBack(
                    reason: error.localizedDescription,
                    rollbackSucceeded: rollbackOK
                )
            }
        }

        let pairs = entries.map {
            RenameTransaction.Pair(originalPath: $0.sourceURL.path, renamedPath: $0.destinationURL.path)
        }
        return RenameTransaction(pairs: pairs)
    }
}
