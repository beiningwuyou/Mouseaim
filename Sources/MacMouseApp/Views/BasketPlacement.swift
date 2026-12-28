import AppKit

/// Choose an open rectangle on the pointer display without reading any pixels
/// or window titles. If the desktop is covered, avoid the current pointer and
/// favour the smallest overlap with ordinary application windows.
enum BasketPlacement {
    @MainActor
    static func visibleWindows(in bounds: CGRect) -> [CGRect] {
        guard let primary = NSScreen.screens.first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [NSDictionary] else { return [] }
        return list.compactMap { info in
            guard info[kCGWindowLayer] as? Int == NSWindow.Level.normal.rawValue,
                  let alpha = info[kCGWindowAlpha] as? Double, alpha > 0.01,
                  let raw = info[kCGWindowBounds] as? NSDictionary,
                  var rect = CGRect(dictionaryRepresentation: raw) else { return nil }
            rect.origin.y = primary.frame.maxY - rect.maxY
            return rect.intersects(bounds) ? rect : nil
        }
    }

    /// Keep the title under the same hand when switching to or from the
    /// compact bar, including after dragging it to another display.
    static func resized(_ frame: CGRect, to size: CGSize, in bounds: CGRect) -> CGRect {
        let width = min(bounds.width, ceil(size.width)), height = min(bounds.height, ceil(size.height))
        return CGRect(x: min(bounds.maxX - width, max(bounds.minX, frame.minX.rounded())),
                      y: min(bounds.maxY - height, max(bounds.minY, frame.maxY.rounded() - height)),
                      width: width, height: height)
    }

    static func frame(size: CGSize, in bounds: CGRect, near point: CGPoint,
                      avoiding windows: [CGRect]) -> CGRect {
        let width = min(bounds.width, size.width), height = min(bounds.height, size.height)
        let right = bounds.maxX - width, top = bounds.maxY - height
        let gap: CGFloat = 18
        var xs = [point.x + gap, point.x - width - gap, point.x - width / 2, bounds.minX, right]
        var ys = [point.y - height / 2, point.y - height - gap, point.y + gap, bounds.minY, top]
        // Bound the work even when a browser has dozens of detached windows.
        let occupied = windows.prefix(24)
        for window in occupied {
            xs += [window.minX - width, window.maxX]
            ys += [window.minY - height, window.maxY]
        }
        let xPositions = Set(xs.map { min(right, max(bounds.minX, $0.rounded())) })
        let yPositions = Set(ys.map { min(top, max(bounds.minY, $0.rounded())) })
        var best = CGRect(x: right, y: top, width: width, height: height)
        var bestScore = CGFloat.infinity
        for x in xPositions.sorted() {
            for y in yPositions.sorted() {
                let frame = CGRect(x: x, y: y, width: width, height: height)
                let distance = hypot(frame.midX - point.x, frame.midY - point.y)
                var score = distance / max(1, hypot(bounds.width, bounds.height))
                if frame.insetBy(dx: -12, dy: -12).contains(point) { score += 100 }
                for window in occupied where frame.intersects(window) {
                    let overlap = frame.intersection(window)
                    score += 1 + overlap.width * overlap.height / max(1, width * height)
                }
                if score < bestScore { bestScore = score; best = frame }
            }
        }
        return best
    }
}
