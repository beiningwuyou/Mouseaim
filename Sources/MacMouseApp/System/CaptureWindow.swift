import AppKit

/// A snapshot of the ordinary window under the original press, before any
/// selection overlays appear. Keep the full global frame for spanning windows.
struct CaptureWindow: Sendable {
    let frame: CGRect
    let id: CGWindowID
    let pid: pid_t

    @MainActor
    static func at(_ point: CGPoint) -> CaptureWindow? {
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [NSDictionary] else { return nil }

        // The on-screen list is front to back. Only inspect geometric and
        // identity metadata. The app's own settings window is also eligible.
        for info in windows {
            guard info[kCGWindowLayer] as? Int == NSWindow.Level.normal.rawValue,
                  let alpha = info[kCGWindowAlpha] as? Double, alpha > 0.01,
                  let bounds = info[kCGWindowBounds] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.contains(point) else { continue }

            // A protected or tiny foreground window must not expose the
            // document behind it. Use manual selection in that case.
            guard let sharing = info[kCGWindowSharingState] as? UInt32,
                  sharing != CGWindowSharingType.none.rawValue,
                  frame.width >= 100, frame.height >= 72,
                  let id = info[kCGWindowNumber] as? CGWindowID, id != kCGNullWindowID,
                  let pid = info[kCGWindowOwnerPID] as? pid_t, pid > 0 else { return nil }
            return CaptureWindow(frame: frame, id: id, pid: pid)
        }
        return nil
    }
}
