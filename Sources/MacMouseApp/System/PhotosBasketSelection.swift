import AppKit
import CryptoKit
import MacMouseCore

/// Address only the already-running Photos process. No library-wide access,
/// application launch, simulated copy, or intermediate general pasteboard.
@MainActor
final class PhotosBasketSelection {
    private var retained: [PhotoExport.Version: PhotoExport] = [:]
    private var stopped = false

    func selectedURLs(frontPID: pid_t) async throws -> [URL] {
        guard !stopped, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier == frontPID, app.bundleIdentifier == "com.apple.Photos" else {
            throw PhotoError.changed
        }
        // Permission checks, Apple events and iCloud-backed file exports can
        // all block. Freeze the selected objects once before the first export.
        let started = ProcessInfo.processInfo.systemUptime
        let task = Task.detached(priority: .userInitiated) {
            func validate() throws {
                try Task.checkCancellation()
                let elapsed = ProcessInfo.processInfo.systemUptime - started
                guard NSRunningApplication(processIdentifier: frontPID)?.isActive == true,
                      CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown) >= elapsed,
                      CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) >= elapsed else {
                    throw PhotoError.changed
                }
            }
            try validate()
            let client = PhotosEvents(pid: frontPID)
            try client.authorize(validate: validate)
            do { return try client.exports(validate: validate) }
            catch let error as PhotoError { throw error }
            catch { try Task.checkCancellation(); throw PhotoError.export }
        }
        let files = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: { task.cancel() }
        try Task.checkCancellation()
        guard !stopped, !app.isTerminated else { throw PhotoError.changed }
        return retainVersions(files)
    }

    /// Commit on the main actor after export. Two simultaneous gestures can
    /// produce the same bytes before either one has populated the cache.
    func retainVersions(_ files: [PhotoExport]) -> [URL] {
        files.map { file in
            if let previous = retained[file.version], previous.isUnchanged { return previous.item.url }
            retained[file.version] = file
            return file.item.url
        }
    }

    func shutdown() {
        stopped = true
        retained.removeAll()
    }
}

private enum PhotoError: String, LocalizedError {
    case changed = "请在「照片」中选中项目后重新双击右键。"
    case denied = "请在「隐私与安全 → 自动化」中允许 Mouseaim 控制「照片」。"
    case retry = "已允许访问「照片」，请确认选中项后再次双击右键。"
    case export = "未能导出全部选中照片，请确认项目可用后重试。"
    var errorDescription: String? { rawValue }
}

/// A fresh private directory per asset avoids collisions between equal names.
/// Keep snapshots stable for deferred attachment readers even after a new edit.
final class PhotoExport: Sendable {
    struct Version: Hashable, Sendable {
        let assetID: String
        let digest: SHA256.Digest
    }
    let version: Version
    let item: FileBasket.Item
    private let modified: Date

    init(assetID: String, render: (URL) throws -> Void) throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("Mouseaim-Photos-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try render(directory)
            let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            guard files.count == 1, let file = files.first,
                  let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? 0) > 0,
                  let modified = info.contentModificationDate,
                  let item = FileBasket([file]).items.first else { throw PhotoError.export }
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            var hash = SHA256()
            while let bytes = try input.read(upToCount: 1_048_576), !bytes.isEmpty {
                try Task.checkCancellation()
                hash.update(data: bytes)
            }
            version = Version(assetID: assetID, digest: hash.finalize())
            self.item = item
            self.modified = modified
        } catch {
            // The directory has not been exposed to the basket yet.
            try? fm.removeItem(at: directory)
            throw error
        }
    }

    var isUnchanged: Bool {
        item.isAvailable && (try? URL(fileURLWithPath: item.url.path).resourceValues(
            forKeys: [.contentModificationDateKey]).contentModificationDate) == modified
    }

    deinit {
        // Never follow a moved item or recursively remove a replacement.
        if isUnchanged { _ = unlink(item.url.path) }
        _ = rmdir(item.url.deletingLastPathComponent().path)
    }
}

struct PhotosEvents {
    typealias Descriptor = NSAppleEventDescriptor
    private let target: Descriptor
    private let send: (Descriptor, TimeInterval) throws -> Descriptor

    init(pid: pid_t, send: @escaping (Descriptor, TimeInterval) throws -> Descriptor = Self.sendEvent) {
        target = Descriptor(processIdentifier: pid)
        self.send = send
    }

    func authorize(validate: () throws -> Void) throws {
        guard let address = target.aeDesc else { throw PhotoError.changed }
        let status = AEDeterminePermissionToAutomateTarget(address, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
        if status == errAEEventWouldRequireUserConsent {
            try validate()
            let result = AEDeterminePermissionToAutomateTarget(address, AEEventClass(typeWildCard), AEEventID(typeWildCard), true)
            throw result == noErr ? PhotoError.retry : PhotoError.denied
        }
        guard status == noErr else { throw PhotoError.denied }
    }

    private func event(_ suite: AEEventClass, _ command: AEEventID) -> Descriptor {
        Descriptor(eventClass: suite, eventID: command, targetDescriptor: target,
                   returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    }

    private static func sendEvent(_ event: Descriptor, timeout: TimeInterval) throws -> Descriptor {
        try Task.checkCancellation()
        let reply = try event.sendEvent(options: [
            .waitForReply, .neverInteract, .dontRecord, .init(rawValue: UInt(kAEDoNotPromptForUserConsent))
        ], timeout: timeout)
        guard reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0 == 0 else {
            throw PhotoError.export
        }
        return reply
    }

    private func read(_ property: OSType, of object: Descriptor = .null()) throws -> Descriptor {
        let record = Descriptor.record()
        record.setDescriptor(.init(typeCode: OSType(cProperty)), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(.init(enumCode: OSType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(.init(typeCode: property), forKeyword: AEKeyword(keyAEKeyData))
        record.setDescriptor(object, forKeyword: AEKeyword(keyAEContainer))
        guard let specifier = record.coerce(toDescriptorType: DescType(typeObjectSpecifier)) else { throw PhotoError.changed }
        let query = event(AEEventClass(kAECoreSuite), AEEventID(kAEGetData))
        query.setParam(specifier, forKeyword: AEKeyword(keyDirectObject))
        guard let value = try send(query, 3).paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else {
            throw PhotoError.changed
        }
        return value
    }

    func exports(validate: () throws -> Void) throws -> [PhotoExport] {
        // Photos.sdef uses 'selc' for selection, not the standard 'sele'.
        try validate()
        let list = try read(0x73656c63)
        try validate()
        guard list.descriptorType == typeAEList else { throw PhotoError.changed }
        return try (0..<list.numberOfItems).map { index in
            guard let object = list.atIndex(index + 1), object.descriptorType == typeObjectSpecifier,
                  let id = try read(OSType(pID), of: object).stringValue, !id.isEmpty else { throw PhotoError.changed }
            return try PhotoExport(assetID: id) { directory in
                let items = Descriptor.list()
                items.insert(object, at: 1)
                let request = event(0x49505853, 0x6578706f) // IPXS / expo
                request.setParam(items, forKeyword: AEKeyword(keyDirectObject))
                request.setParam(.init(fileURL: directory), forKeyword: 0x696e7368) // insh
                request.setParam(.init(boolean: false), forKeyword: 0x75734d41) // usMA, rendered version only
                _ = try send(request, 120)
            }
        }
    }
}
