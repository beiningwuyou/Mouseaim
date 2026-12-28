import AppKit

extension NSWindow {
    /// Keep the hit regions stationary. Only animate the very first presentation,
    /// never a tool switch, a drag, a selection change or dismissal.
    func presentPalette(takingFocus: Bool = false) {
        let fade = !isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        animationBehavior = .none
        if !isVisible { alphaValue = fade ? 0.42 : 1 }
        if takingFocus { makeKeyAndOrderFront(nil) }
        else { orderFrontRegardless() }
        if fade {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().alphaValue = 1
            }
        }
    }
}

enum PalettePlacement {
    /// Preserve the dragged top edge as the content grows. Keep every control reachable.
    static func frame(anchor: NSPoint, height: CGFloat, in visible: NSRect, panelWidth: CGFloat) -> NSRect {
        let area = visible.insetBy(dx: 12, dy: 12)
        let w = min(panelWidth, area.width), h = min(height, area.height)
        return NSRect(x: min(max(anchor.x, area.minX), area.maxX - w).rounded(),
                      y: min(max(anchor.y - h, area.minY), area.maxY - h).rounded(),
                      width: w, height: h)
    }

    /// AppKit coordinates. Prefer the closest free space below the user’s selection.
    /// For large selections or small screens, try the other sides before accepting overlap.
    static func placement(near point: NSPoint, avoiding selection: NSRect?, size: NSSize,
                          in visible: NSRect, previous: NSRect? = nil, minimumHeight: CGFloat) -> NSRect {
        let cursor = NSRect(x: point.x - 14, y: point.y - 16, width: 28, height: 32)
        let selected = selection?.intersection(visible) ?? .null
        let avoid = selected.isEmpty ? cursor : selected.insetBy(dx: -10, dy: -10)
        let w = size.width, h = size.height
        func candidates(around rect: NSRect) -> [NSPoint] {
            [NSPoint(x: point.x - w / 2, y: rect.minY),
             NSPoint(x: point.x - w / 2, y: rect.maxY + h),
             NSPoint(x: rect.maxX, y: point.y + h / 2),
             NSPoint(x: rect.minX - w, y: point.y + h / 2)]
        }
        var anchors = candidates(around: cursor)
        if !selected.isEmpty { anchors += candidates(around: avoid) }
        if let previous {
            anchors.insert(NSPoint(x: previous.midX - w / 2, y: previous.maxY), at: 0)
        }
        var frames = anchors.map { frame(anchor: $0, height: h, in: visible, panelWidth: w) }
        // A long response may not fit on either side of a central pointer.
        // Give the native text views a shorter viewport before covering it.
        let safe = visible.insetBy(dx: 12, dy: 12)
        let minimum = max(minimumHeight, h * 0.55)
        func addShorterFrames(around rect: NSRect) {
            let x = point.x - w / 2
            for (top, bottom) in [(rect.minY.rounded(.down), safe.minY), (safe.maxY, rect.maxY.rounded(.up))] {
                let available = top - bottom
                guard available >= minimum, available < h else { continue }
                frames.append(frame(anchor: NSPoint(x: x, y: top), height: available, in: visible, panelWidth: w))
            }
        }
        if !selected.isEmpty && frames.allSatisfy({ $0.intersects(avoid) || $0.intersects(cursor) }) {
            addShorterFrames(around: avoid)
        }
        if frames.allSatisfy({ $0.intersects(cursor) }) { addShorterFrames(around: cursor) }
        func score(_ rect: NSRect) -> CGFloat {
            let overlap = rect.intersection(avoid)
            let area = overlap.isEmpty ? 0 : overlap.width * overlap.height
            let cursorPenalty: CGFloat = rect.intersects(cursor) ? 1_000_000 : 0
            let aim = previous.map { NSPoint(x: $0.midX, y: $0.maxY - h / 2) } ?? point
            let distance = hypot(rect.midX - aim.x, rect.midY - aim.y)
            return cursorPenalty + area + distance * 0.25 + max(0, h - rect.height)
        }
        return frames.min { score($0) < score($1) } ?? frames[0]
    }
}
