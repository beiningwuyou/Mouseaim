import Foundation

public enum DeviceTransport: String, Codable, Equatable, Sendable {
    case bluetooth = "蓝牙"
    case bluetoothLowEnergy = "低功耗蓝牙"
    case usb = "USB 有线"
    case wireless24GHz = "2.4 GHz 接收器"
    case unknown = "已连接"
}

public struct DetectedMouseDevice: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let productName: String
    public let vendorID: Int
    public let productID: Int
    public let transport: DeviceTransport
    public let isHarpeAce: Bool
    public let isExternalMouse: Bool

    public init(
        id: String,
        productName: String,
        vendorID: Int,
        productID: Int,
        transport: DeviceTransport,
        isHarpeAce: Bool,
        isExternalMouse: Bool = true
    ) {
        self.id = id
        self.productName = productName
        self.vendorID = vendorID
        self.productID = productID
        self.transport = transport
        self.isHarpeAce = isHarpeAce
        self.isExternalMouse = isExternalMouse
    }

    public var vidHex: String {
        String(format: "0x%04X", vendorID)
    }

    public var pidHex: String {
        String(format: "0x%04X", productID)
    }
}

public enum DeviceTapGateDecision: Equatable, Sendable {
    case allow(warning: String?)
    case blockDisconnected(reason: String)
    case blockAmbiguousMultipleMice(reason: String)

    public var allowsTap: Bool {
        if case .allow = self { return true }
        return false
    }
}

public enum DeviceRegistry {
    public static let marketingName = "ROG 龙鳞 Ace · Aim Lab 合作版"
    public static let hardwareModel = "ROG Harpe Ace Aim Lab Edition"
    /// Verified ASUS vendor ID and host-verified Bluetooth PID (no unverified numeric PIDs).
    public static let asusVendorID = 0x0B05
    public static let harpeAceBluetoothPID = 0x1A96

    public static func isVerifiedHarpeAce(productName: String, vendorID: Int, productID: Int) -> Bool {
        if vendorID == asusVendorID && productID == harpeAceBluetoothPID {
            return true
        }
        let upper = productName.uppercased()
        // Accurate ASUS ROG Harpe Ace product name matching for USB / 2.4 GHz modes without guessing PIDs.
        if vendorID == asusVendorID && (upper.contains("HARPE ACE") || upper.contains("ROG HARPE")) {
            return true
        }
        if upper.contains("ROG HARPE ACE") || upper.contains("HARPE ACE AIM LAB") {
            return true
        }
        return false
    }

    public static func classify(
        productName: String,
        vendorID: Int,
        productID: Int,
        transportRaw: String?,
        locationID: Int? = nil
    ) -> DetectedMouseDevice {
        let upper = productName.uppercased()
        let isHarpeAce = isVerifiedHarpeAce(productName: productName, vendorID: vendorID, productID: productID)

        let transport: DeviceTransport
        let raw = (transportRaw ?? "").lowercased()
        if raw.contains("lowenergy") || raw.contains("low energy") || raw == "ble" || (vendorID == asusVendorID && productID == harpeAceBluetoothPID) {
            transport = .bluetoothLowEnergy
        } else if raw.contains("bluetooth") {
            transport = .bluetooth
        } else if raw.contains("usb") {
            if upper.contains("RECEIVER") || upper.contains("DONGLE") || upper.contains("LOGI BOLT") || upper.contains("OMNI") || upper.contains("2.4") {
                transport = .wireless24GHz
            } else {
                transport = .usb
            }
        } else {
            transport = .unknown
        }

        let isTrackpad = upper.contains("TRACKPAD")
            || upper.contains("APPLE INTERNAL")
            || upper.contains("MAGIC TRACKPAD")
        // A shared receiver may expose several collections for one mouse.
        // Deduplicate those without hiding identical devices on other USB ports.
        let location = locationID.flatMap { $0 > 0 ? "-\($0)" : nil } ?? ""
        let id = "\(vendorID)-\(productID)-\(productName)\(location)"
        return DetectedMouseDevice(
            id: id,
            productName: productName.isEmpty ? "未知鼠标" : productName,
            vendorID: vendorID,
            productID: productID,
            transport: transport,
            isHarpeAce: isHarpeAce,
            isExternalMouse: !isTrackpad
        )
    }

    public static func preferredDevice(from devices: [DetectedMouseDevice]) -> DetectedMouseDevice? {
        if let exactBT = devices.first(where: { $0.vendorID == asusVendorID && $0.productID == harpeAceBluetoothPID }) {
            return exactBT
        }
        if let anyHarpe = devices.first(where: \.isHarpeAce) {
            return anyHarpe
        }
        return devices.first(where: \.isExternalMouse)
    }

    /// Evaluates whether the global CGEventTap should run given currently connected HID mice and user device scope.
    /// In `.harpeAceOnly` mode:
    /// - Target disconnected -> stop immediately.
    /// - Target connected alongside other indistinguishable external mice -> stop conservatively and warn in UI.
    /// - Only Harpe Ace connected -> allow.
    public static func evaluateTapGate(
        devices: [DetectedMouseDevice],
        scope: MouseDeviceScope
    ) -> DeviceTapGateDecision {
        let externalMice = devices.filter { $0.isExternalMouse || $0.isHarpeAce }
        let harpeDevices = externalMice.filter(\.isHarpeAce)
        let otherExternalMice = externalMice.filter { !$0.isHarpeAce }

        switch scope {
        case .harpeAceOnly:
            guard !harpeDevices.isEmpty else {
                return .blockDisconnected(reason: "未检测到 ROG 龙鳞 Ace，已暂停外接鼠标增强。")
            }
            if !otherExternalMice.isEmpty {
                let others = otherExternalMice.map(\.productName).joined(separator: "、")
                return .blockAmbiguousMultipleMice(
                    reason: "同时检测到其他外接鼠标（\(others)），因系统事件无法按设备逐条隔离，已保守暂停监听；请断开其他鼠标或在通用设置切换为「全部外接鼠标」。"
                )
            }
            return .allow(warning: nil)

        case .allExternalMice:
            guard !externalMice.isEmpty else {
                return .blockDisconnected(reason: "未检测到外接鼠标，已暂停外接鼠标增强。")
            }
            let warning = externalMice.count > 1
                ? "当前为「全部外接鼠标」模式，共检测到 \(externalMice.count) 台外接鼠标（连续滚动始终放行）。"
                : nil
            return .allow(warning: warning)
        }
    }
}
