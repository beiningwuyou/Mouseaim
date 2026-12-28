import Foundation
import ServiceManagement

/// A snapshot of macOS's decision. The JSON preference never authorizes a registration.
struct LoginItemState: Equatable {
    let status: SMAppService.Status
    private(set) var failure: String?

    var isEnabled: Bool { status == .enabled }
    var needsSettings: Bool {
        status == .requiresApproval || failure != nil
    }

    var label: String {
        switch status {
        case .enabled: "已开启"
        case .notRegistered: "未开启"
        case .requiresApproval: "需在系统设置中允许"
        case .notFound: failure == nil ? "未开启" : "系统未识别登录项"
        @unknown default: "无法确认状态"
        }
    }

    var guidance: String? {
        switch status {
        case .requiresApproval:
            "请在「系统设置」的登录项中允许 Mouseaim 登录时打开。"
        case .notFound where failure != nil:
            "请检查系统登录项。若仍有旧版 MacMouse，请移除旧项后重试。"
        default:
            nil
        }
    }

    static func request(
        _ enabled: Bool,
        readStatus: () -> SMAppService.Status,
        apply: (Bool) throws -> Void
    ) -> Self {
        // Recheck immediately before changing anything. A user can revoke approval elsewhere.
        let current = Self(status: readStatus())
        guard current.isEnabled != enabled, current.status != .requiresApproval else { return current }
        let failure: NSError?
        do {
            try apply(enabled)
            failure = nil
        } catch {
            failure = error as NSError
        }

        var result = Self(status: readStatus())
        // A racing registration can throw "already registered" and still reach the intended state.
        guard result.status != (enabled ? .enabled : .notRegistered),
              result.status != .requiresApproval else { return result }
        let action = enabled ? "开启" : "关闭"
        if let failure {
            result.failure = "无法\(action)。\(explanation(for: failure))"
        } else if enabled || result.status != .notFound {
            result.failure = "macOS 尚未确认\(action)登录时启动，请检查系统登录项。"
        }
        return result
    }

    private static func explanation(for error: NSError) -> String {
        if #available(macOS 15, *), error.domain == SMAppServiceErrorDomain {
            switch error.code {
            case Int(kSMErrorInvalidSignature):
                return "应用签名未通过登录项验证。"
            case Int(kSMErrorLaunchDeniedByUser):
                return "请在系统登录项中允许 Mouseaim。"
            case Int(kSMErrorAlreadyRegistered):
                return "登录项已注册，请在系统设置中检查是否已允许。"
            default:
                break
            }
        }
        return "\(error.localizedDescription)（\(error.domain) \(error.code)）"
    }
}
