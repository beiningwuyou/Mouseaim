import AppKit
import Carbon.HIToolbox
import MacMouseCore

/// User clicked Paste on the nonactivating basket. Do not change apps, send
/// Return or retry. If the target changes the user can still paste the file URLs.
@MainActor
enum BasketPaste {
    static func sendToFrontApplication() -> Bool {
        let stamp = NSPasteboard.general.changeCount
        guard let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated,
              acceptsTarget(pid: app.processIdentifier, bundle: app.bundleIdentifier),
              !IsSecureEventInputEnabled(), EventTapController.access() == .global,
              let keys = pasteEvents(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              stamp == NSPasteboard.general.changeCount else { return false }
        for key in keys { key.postToPid(app.processIdentifier) }
        return true
    }

    static func acceptsTarget(pid: pid_t, bundle: String?) -> Bool {
        guard let bundle, pid > 0, pid != getpid(), !ClipboardContent.shouldIgnore(type: bundle) else { return false }
        // A user still collecting files should not accidentally duplicate them
        // into the source folder or import them back into their Photos library.
        return BasketRightClick.Source(app: bundle) == nil && bundle != "local.macmouse.app"
    }

    static func pasteEvents() -> [CGEvent]? {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else { return nil }
        for event in [down, up] {
            event.flags = .maskCommand
            event.setIntegerValueField(.eventSourceUserData, value: SystemActionExecutor.syntheticEventTag)
        }
        return [down, up]
    }
}
