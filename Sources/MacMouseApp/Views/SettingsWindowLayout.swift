import AppKit

/// Use the measured content width even during live resize and frame restoration.
/// These are window dimensions in points, independent of the display scale.
enum SettingsWindowLayout {
    static let initialSize = CGSize(width: 1060, height: 702)
    static let minimumSize = CGSize(width: 760, height: 550)
    static let sidebarRange: ClosedRange<CGFloat> = 174...204
    static let defaultSidebar: CGFloat = 192
    static let collapseWidth: CGFloat = 844

    static func fitsSidebar(width: CGFloat) -> Bool {
        width >= collapseWidth
    }

    /// Preserve the top edge when repairing a saved size. A previously
    /// disconnected or smaller display must not leave the title bar unreachable.
    static func restoredFrame(_ frame: CGRect, minimum: CGSize, visible: CGRect) -> CGRect {
        let width = min(max(frame.width, minimum.width), visible.width)
        let height = min(max(frame.height, minimum.height), visible.height)
        return CGRect(x: min(max(frame.minX, visible.minX), visible.maxX - width),
                      y: min(max(frame.maxY - height, visible.minY), visible.maxY - height),
                      width: width, height: height)
    }

    @MainActor
    static func constrain(_ window: NSWindow) {
        // NSHostingController installation and AppKit frame restoration can
        // both change constraints set on the initial, empty NSWindow.
        guard let content = window.contentView else { return }
        let bounds = (window.screen ?? NSScreen.main)?.visibleFrame
        let minimum = CGSize(width: min(minimumSize.width, bounds?.width ?? minimumSize.width),
                             height: min(minimumSize.height, bounds?.height ?? minimumSize.height))
        // NSWindow.contentMinSize is discarded as soon as this Auto Layout
        // window is ordered. Constrain the hosting view, not the split columns.
        NSLayoutConstraint.activate([
            content.widthAnchor.constraint(greaterThanOrEqualToConstant: minimum.width),
            content.heightAnchor.constraint(greaterThanOrEqualToConstant: minimum.height)
        ])
        guard let bounds else { return }
        let outer = window.frameRect(forContentRect: CGRect(origin: .zero, size: minimum)).size
        let frame = restoredFrame(window.frame, minimum: outer, visible: bounds)
        if window.frame != frame { window.setFrame(frame, display: false) }
    }
}
