import AppKit
import CoreGraphics
import Foundation
import MacMouseCore

/// Executes native macOS keyboard/mouse actions via tagged CGEvent (never re-captured)
/// and NSWorkspace/Process actions without private APIs.
public enum SystemActionExecutor {
    /// ASCII "MACMOUSE" marker written to eventSourceUserData so CGEventTap ignores synthetic events.
    public static let syntheticEventTag: Int64 = 0x4D41434D4F555345

    public static func postKeyStroke(_ stroke: KeyStroke) {
        var flags = cgFlags(from: stroke.modifiers)
        // The system includes this flag for arrow keys, even on full keyboards.
        if (0x7B...0x7E).contains(stroke.keyCode) { flags.insert(.maskSecondaryFn) }
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: stroke.keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: stroke.keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: syntheticEventTag)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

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
        if actionID.hasPrefix("kbd-"), let stroke = ShortcutParser.parse(actionID) {
            postKeyStroke(stroke)
            return
        }

        if let custom = config.customActions[actionID] {
            executeCustomAction(custom)
            return
        }

        switch actionID {
        case "back":
            postKeyStroke(KeyStroke(keyCode: 0x21, modifiers: [.command], display: "⌘["))
        case "forward":
            postKeyStroke(KeyStroke(keyCode: 0x1E, modifiers: [.command], display: "⌘]"))
        case "prev":
            postKeyStroke(KeyStroke(keyCode: 0x7B, modifiers: [.control], display: "⌃←"))
        case "next":
            postKeyStroke(KeyStroke(keyCode: 0x7C, modifiers: [.control], display: "⌃→"))
        case "mission":
            postKeyStroke(KeyStroke(keyCode: 0x7E, modifiers: [.control], display: "⌃↑"))
        case "expose":
            postKeyStroke(KeyStroke(keyCode: 0x7D, modifiers: [.control], display: "⌃↓"))
        case "desk":
            postKeyStroke(KeyStroke(keyCode: 0x67, modifiers: [], display: "F11"))
        case "screen":
            postKeyStroke(KeyStroke(keyCode: 0x15, modifiers: [.command, .shift], display: "⇧⌘4"))
        case "search":
            postKeyStroke(KeyStroke(keyCode: 0x31, modifiers: [.command], display: "⌘空格"))
        case "copy":
            postKeyStroke(KeyStroke(keyCode: 0x08, modifiers: [.command], display: "⌘C"))
        case "paste":
            postKeyStroke(KeyStroke(keyCode: 0x09, modifiers: [.command], display: "⌘V"))
        case "cut":
            postKeyStroke(KeyStroke(keyCode: 0x07, modifiers: [.command], display: "⌘X"))
        case "undo":
            postKeyStroke(KeyStroke(keyCode: 0x06, modifiers: [.command], display: "⌘Z"))
        case "save":
            postKeyStroke(KeyStroke(keyCode: 0x01, modifiers: [.command], display: "⌘S"))
        case "all":
            postKeyStroke(KeyStroke(keyCode: 0x00, modifiers: [.command], display: "⌘A"))
        case "close", "closeTab":
            postKeyStroke(KeyStroke(keyCode: 0x0D, modifiers: [.command], display: "⌘W"))
        case "newtab":
            postKeyStroke(KeyStroke(keyCode: 0x11, modifiers: [.command], display: "⌘T"))
        case "restoreTab":
            postKeyStroke(KeyStroke(keyCode: 0x11, modifiers: [.command, .shift], display: "⇧⌘T"))
        case "refresh":
            postKeyStroke(KeyStroke(keyCode: 0x0F, modifiers: [.command], display: "⌘R"))
        case "zoom":
            postKeyStroke(KeyStroke(keyCode: 0x18, modifiers: [.command], display: "⌘="))
        case "url":
            guard let front = NSWorkspace.shared.frontmostApplication,
                  BrowserFamily.match(front.bundleIdentifier) != nil else { return }
            let pid = front.processIdentifier
            postKeyStroke(KeyStroke(keyCode: 0x25, modifiers: [.command], display: "⌘L"))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                postKeyStroke(KeyStroke(keyCode: 0x08, modifiers: [.command], display: "⌘C"))
            }
        case "new", "md", "text", "path", "filename", "stem", "content", "rename", "terminal", "app", "favorites",
             "commands", "createFolder", "snip", "record", "fullScreenshot", "fullRecord", "translateObject", "translateArea", "pageOCR", "clipboard", "ai",
             "fileBasket", "addToBasket", "saveClipboard", "moveTo", "copyTo":
            onFinderAction?(actionID)
        default:
            break
        }
    }

    @MainActor
    private static func executeCustomAction(_ action: CustomAction) {
        switch action.type {
        case .shortcut:
            if let stroke = ShortcutParser.parse(action.target) {
                postKeyStroke(stroke)
            }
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

    private static func cgFlags(from modifiers: ShortcutModifiers) -> CGEventFlags {
        var flags: CGEventFlags = []
        if modifiers.contains(.control) { flags.insert(.maskControl) }
        if modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if modifiers.contains(.shift) { flags.insert(.maskShift) }
        if modifiers.contains(.command) { flags.insert(.maskCommand) }
        return flags
    }
}
