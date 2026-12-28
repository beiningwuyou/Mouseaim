/// Only an all-apps grant can enable global remapping. A failed event tap is
/// not evidence that the user denied accessibility access.
public enum MouseAccess: String, Equatable, Sendable {
    case missing, limited, global

    public init(trusted: Bool, allApplications: Bool?) {
        if let allApplications {
            self = allApplications ? .global : (trusted ? .limited : .missing)
        } else {
            self = trusted ? .global : .missing
        }
    }

    public var label: String {
        switch self {
        case .missing: "未授权"
        case .limited: "仅部分应用"
        case .global: "已授权"
        }
    }
}

public enum EventTapStatus: Equatable, Sendable {
    case inactive(reason: String)
    case active(warning: String?)
    case permissionMissing, limitedAccess
    case deviceDisconnected(reason: String)
    case ambiguousDevicesPaused(reason: String)
    case tapUnavailable

    public var isRunning: Bool {
        if case .active = self { return true }
        return false
    }

    public var summary: String {
        switch self {
        case .inactive(let reason): reason
        case .active: "增强已开启"
        case .permissionMissing: "需要辅助功能权限"
        case .limitedAccess: "需要所有应用权限"
        case .deviceDisconnected: "等待鼠标连接"
        case .ambiguousDevicesPaused: "已连接多台鼠标"
        case .tapUnavailable: "鼠标监听未启动"
        }
    }

    public static func evaluate(allowTap: Bool, enabled: Bool, access: MouseAccess,
                                devices: DeviceTapGateDecision, listening: Bool) -> Self {
        guard allowTap else { return .inactive(reason: "预览模式") }
        guard enabled else { return .inactive(reason: "增强已暂停") }
        guard access != .missing else { return .permissionMissing }
        guard access == .global else { return .limitedAccess }
        switch devices {
        case .blockDisconnected(let reason): return .deviceDisconnected(reason: reason)
        case .blockAmbiguousMultipleMice(let reason): return .ambiguousDevicesPaused(reason: reason)
        case .allow(let warning): return listening ? .active(warning: warning) : .tapUnavailable
        }
    }
}
