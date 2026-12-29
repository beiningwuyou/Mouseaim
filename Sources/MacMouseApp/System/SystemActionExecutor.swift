import AppKit
import CoreGraphics
import Foundation
import MacMouseCore

/// Executes native application commands and tagged mouse events (never re-captured)
/// and NSWorkspace/Process actions without private APIs.
public enum SystemActionExecutor {
    /// ASCII "MACMOUSE" marker written to eventSourceUserData so CGEventTap ignores synthetic events.
    public static let syntheticEventTag: Int64 = 0x4D41434D4F555345

    @MainActor private static let notice = QuickToolNotice()

    public static func replayNativeMouseClick(button: MouseButtonID, at point: Point2D) {
        let cgPoint = CGPoint(x: point.x, y: point.y)
        let cgButton: CGMouseButton
        let downType: CGEventType
        let upType: CGEventType
        switch button {
        case .left:
            cgButton = .left
            downType = .leftMouseDown
            upType = .leftMouseUp
        case .right:
            cgButton = .right
            downType = .rightMouseDown
            upType = .rightMouseUp
        case .middle:
            cgButton = .center
            downType = .otherMouseDown
            upType = .otherMouseUp
        case .back, .front:
            cgButton = CGMouseButton(rawValue: UInt32(button.cgButtonNumber)) ?? .center
            downType = .otherMouseDown
            upType = .otherMouseUp
        }
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: cgPoint, mouseButton: cgButton),
              let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: cgPoint, mouseButton: cgButton) else {
            return
        }
        down.setIntegerValueField(.mouseEventButtonNumber, value: button.cgButtonNumber)
        up.setIntegerValueField(.mouseEventButtonNumber, value: button.cgButtonNumber)
        down.setIntegerValueField(.mouseEventClickState, value: 1)
        up.setIntegerValueField(.mouseEventClickState, value: 1)
        down.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    /// Emits a single tagged mouseDown at `point` so a dragged native button proceeds as a real OS drag.
    public static func postNativeMouseDown(button: MouseButtonID, at point: Point2D) {
        let cgPoint = CGPoint(x: point.x, y: point.y)
        let cgButton: CGMouseButton
        let downType: CGEventType
        switch button {
        case .left:
            cgButton = .left
            downType = .leftMouseDown
        case .right:
            cgButton = .right
            downType = .rightMouseDown
        case .middle:
            cgButton = .center
            downType = .otherMouseDown
        case .back, .front:
            cgButton = CGMouseButton(rawValue: UInt32(button.cgButtonNumber)) ?? .center
            downType = .otherMouseDown
        }
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: cgPoint, mouseButton: cgButton) else {
            return
        }
        down.setIntegerValueField(.mouseEventButtonNumber, value: button.cgButtonNumber)
        down.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        down.post(tap: .cghidEventTap)
    }

    public static func postSmoothScrollDelta(deltaY: Double, deltaX: Double = 0) {
        let py = Int32(deltaY.rounded())
        let px = Int32(deltaX.rounded())
        guard py != 0 || px != 0 else { return }
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: py, wheel2: px, wheel3: 0) else {
            return
        }
        event.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        event.post(tap: .cghidEventTap)
    }

    @MainActor
    public static func execute(
        actionID: String,
        config: MacMouseConfiguration,
        onFinderAction: ((String) -> Void)? = nil
    ) {
        if actionID == "none" || actionID == "native" || actionID == "panel" || actionID == "region" {
            return
        }

        if ActionCatalog.quickToolIDs.contains(actionID) || BrowserTool(id: actionID) != nil {
            onFinderAction?(actionID)
            return
        }
        guard !actionID.hasPrefix("kbd-") else { return }

        if let custom = config.customActions[actionID] {
            executeCustomAction(custom)
            return
        }

        switch actionID {
        case "back", "forward", "copy", "cut", "undo", "save", "all", "close", "closeTab",
             "newtab", "restoreTab", "refresh", "zoom", "url":
            guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
            if !NativeMenuAction.invoke(actionID, pid: pid) {
                let name = ActionCatalog.builtInByID[actionID]?.title ?? "这个操作"
                notice.show("当前窗口没有可用的「\(name)」菜单项。", nearPointer: true)
            }
        case "prev", "next":
            if !DesktopSwipeEvent.switchOneSpace(next: actionID == "next") {
                notice.show("系统暂不支持切换桌面的手势。", nearPointer: true)
            }
        case "mission", "expose", "desk", "search":
            let launch = Process()
            let spotlight = actionID == "search"
            launch.executableURL = URL(fileURLWithPath: spotlight
                ? "/System/Library/CoreServices/Spotlight.app/Contents/MacOS/Spotlight"
                : "/System/Applications/Mission Control.app/Contents/MacOS/Mission Control")
            if actionID == "desk" { launch.arguments = ["1"] }
            if actionID == "expose" { launch.arguments = ["2"] }
            do { try launch.run() }
            catch { notice.show("无法打开该系统功能。", nearPointer: true) }
        case "new", "md", "text", "path", "filename", "stem", "content", "rename", "terminal", "app", "favorites",
             "createFolder",
             "fileBasket", "addToBasket", "saveClipboard", "moveTo", "copyTo":
            onFinderAction?(actionID)
        default:
            break
        }
    }

    @MainActor
    private static func executeCustomAction(_ action: CustomAction) {
        switch action.type {
        case .shortcut: return
        case .openApp:
            let trimmed = action.target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let workspace = NSWorkspace.shared
            if let appURL = workspace.urlForApplication(withBundleIdentifier: trimmed) {
                workspace.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
            } else {
                let candidate = URL(fileURLWithPath: "/Applications/\(trimmed).app")
                if FileManager.default.fileExists(atPath: candidate.path) {
                    workspace.openApplication(at: candidate, configuration: NSWorkspace.OpenConfiguration())
                }
            }
        case .appleShortcut:
            ShortcutLibrary.run(action.target)
        case .openURL:
            if let url = URL(string: action.target.trimmingCharacters(in: .whitespacesAndNewlines)),
               let scheme = url.scheme?.lowercased(),
               ["http", "https"].contains(scheme) {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
