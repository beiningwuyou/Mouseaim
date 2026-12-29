import Foundation
import IOKit
import IOKit.hid
import MacMouseCore

/// Discover mice from IORegistry metadata and watch hot-plug notifications
/// without opening an input stream or asking for Input Monitoring.
@MainActor
public final class HIDDeviceMonitor {
    public private(set) var devices: [DetectedMouseDevice] = []
    public var onDevicesChanged: (([DetectedMouseDevice]) -> Void)?

    private var notificationPort: IONotificationPortRef?
    private var matchIterator: io_iterator_t = 0
    private var removeIterator: io_iterator_t = 0
    private var isMonitoring = false
    private var rescan: Task<Void, Never>?

    public init() {}

    @discardableResult
    public func scanNow() -> [DetectedMouseDevice] {
        let found = Self.enumerateConnectedMice()
        devices = found
        onDevicesChanged?(found)
        return found
    }

    private func scheduleRescan() {
        guard isMonitoring else { return }
        rescan?.cancel()
        rescan = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let self, self.isMonitoring else { return }
            self.scanNow()
        }
    }

    public func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true
        scanNow()

        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notificationPort = port
        let runLoopSource = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)

        let unmanagedSelf = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { refcon, iterator in
            while case let service = IOIteratorNext(iterator), service != 0 {
                IOObjectRelease(service)
            }
            guard let refcon else { return }
            let monitor = Unmanaged<HIDDeviceMonitor>.fromOpaque(refcon).takeUnretainedValue()
            Task { @MainActor in
                monitor.scheduleRescan()
            }
        }

        if let matchDict = IOServiceMatching("IOHIDDevice") {
            let kr = IOServiceAddMatchingNotification(
                port,
                kIOFirstMatchNotification,
                matchDict,
                callback,
                unmanagedSelf,
                &matchIterator
            )
            if kr == KERN_SUCCESS {
                while case let service = IOIteratorNext(matchIterator), service != 0 {
                    IOObjectRelease(service)
                }
            }
        }

        if let termDict = IOServiceMatching("IOHIDDevice") {
            let kr = IOServiceAddMatchingNotification(
                port,
                kIOTerminatedNotification,
                termDict,
                callback,
                unmanagedSelf,
                &removeIterator
            )
            if kr == KERN_SUCCESS {
                while case let service = IOIteratorNext(removeIterator), service != 0 {
                    IOObjectRelease(service)
                }
            }
        }
    }

    public func stop() {
        guard isMonitoring else { return }
        isMonitoring = false
        rescan?.cancel()
        rescan = nil
        if matchIterator != 0 {
            IOObjectRelease(matchIterator)
            matchIterator = 0
        }
        if removeIterator != 0 {
            IOObjectRelease(removeIterator)
            removeIterator = 0
        }
        if let port = notificationPort {
            let source = IONotificationPortGetRunLoopSource(port).takeUnretainedValue()
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            IONotificationPortDestroy(port)
            notificationPort = nil
        }
    }

    nonisolated public static func enumerateConnectedMice() -> [DetectedMouseDevice] {
        guard let matching = IOServiceMatching("IOHIDDevice") else { return [] }
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
        guard kr == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }

        var results: [DetectedMouseDevice] = []
        var seenIDs: Set<String> = []

        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }

            if property(entry, key: kIOHIDBuiltInKey) == true { continue }

            let device = DeviceRegistry.classify(
                productName: property(entry, key: kIOHIDProductKey) ?? "",
                vendorID: property(entry, key: kIOHIDVendorIDKey) ?? 0,
                productID: property(entry, key: kIOHIDProductIDKey) ?? 0,
                transportRaw: property(entry, key: kIOHIDTransportKey),
                locationID: property(entry, key: kIOHIDLocationIDKey)
            )
            guard reportsMouse(
                device,
                primaryPage: property(entry, key: kIOHIDPrimaryUsagePageKey) ?? 0,
                primaryUsage: property(entry, key: kIOHIDPrimaryUsageKey) ?? 0,
                pairs: property(entry, key: kIOHIDDeviceUsagePairsKey) ?? []
            ) else { continue }
            if seenIDs.insert(device.id).inserted {
                results.append(device)
            }
        }

        return results.sorted { lhs, rhs in
            if lhs.isHarpeAce != rhs.isHarpeAce { return lhs.isHarpeAce }
            return (lhs.productName, lhs.id) < (rhs.productName, rhs.id)
        }
    }

    nonisolated static func reportsMouse(_ device: DetectedMouseDevice, primaryPage: Int, primaryUsage: Int,
                                         pairs: [[String: Int]]) -> Bool {
        // Trackpads and tablets may advertise a compatibility mouse as their primary collection.
        // Magic Mouse can advertise both touch and mouse usage on one interface.
        // Keep the mouse requirement and never trust a digitizer-only collection.
        let magicMouse = device.vendorID == 0x05ac && device.productName.localizedCaseInsensitiveContains("Magic Mouse")
        guard device.isExternalMouse, !device.productName.localizedCaseInsensitiveContains("touchpad"),
              primaryPage != kHIDPage_Digitizer,
              magicMouse || !pairs.contains(where: { $0[kIOHIDDeviceUsagePageKey] == kHIDPage_Digitizer }) else { return false }

        // A composite receiver may list the keyboard first. Both parts of the
        // mouse usage must occur in the same collection.
        if primaryPage == kHIDPage_GenericDesktop && primaryUsage == kHIDUsage_GD_Mouse { return true }
        if pairs.contains(where: {
            $0[kIOHIDDeviceUsagePageKey] == kHIDPage_GenericDesktop && $0[kIOHIDDeviceUsageKey] == kHIDUsage_GD_Mouse
        }) { return true }

        // Keep the verified Harpe fallback for missing or vendor-only metadata.
        func unspecified(_ page: Int) -> Bool {
            page == 0 || page >= kHIDPage_VendorDefinedStart
        }
        return device.isHarpeAce && unspecified(primaryPage)
            && pairs.allSatisfy { unspecified($0[kIOHIDDeviceUsagePageKey] ?? 0) }
    }

    nonisolated private static func property<Value>(_ entry: io_registry_entry_t, key: String) -> Value? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Value
    }
}
