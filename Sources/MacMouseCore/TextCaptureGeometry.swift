import CoreGraphics

public enum TextCaptureGeometry {
    /// Use the display containing the largest part of the selection. The
    /// pointer can be on the other display (or just outside both) at release.
    public static func preferredDisplay(for rect: CGRect, displays: [CGRect]) -> Int? {
        guard !rect.isInfinite, !rect.isEmpty else { return nil }
        var largest: CGFloat = 0
        var index: Int?
        for (i, display) in displays.enumerated() {
            let part = rect.intersection(display)
            guard !part.isEmpty else { continue }
            let area = part.width * part.height
            if area > largest { largest = area; index = i }
        }
        return index
    }

    /// Round inwards. A fractional accessibility frame should never introduce
    /// pixels from adjacent text, a window title, or a neighbouring image.
    public static func imageRegion(_ image: CGRect, at press: CGPoint, window: CGRect) -> CGRect? {
        guard !image.isInfinite, !window.isInfinite, image.contains(press), window.contains(press)
        else { return nil }
        let part = image.intersection(window)
        let x = part.minX.rounded(.up), y = part.minY.rounded(.up)
        let width = part.maxX.rounded(.down) - x, height = part.maxY.rounded(.down) - y
        guard width >= 2, height >= 2 else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
