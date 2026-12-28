import CoreGraphics
import CoreText
import Foundation

enum PinEditorTool: CaseIterable {
    case crop, mask, mosaic, arrow, rectangle, pen, text

    static let annotations: [PinEditorTool] = [.arrow, .rectangle, .pen, .text]

    var title: String {
        switch self {
        case .crop: "裁剪"
        case .mask: "打码"
        case .mosaic: "马赛克"
        case .arrow: "箭头"
        case .rectangle: "矩形"
        case .pen: "画笔"
        case .text: "文字"
        }
    }

    var symbol: String {
        switch self {
        case .crop: "crop"
        case .mask: "rectangle.fill"
        case .mosaic: "checkerboard.rectangle"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .pen: "pencil.tip"
        case .text: "textformat"
        }
    }
}

/// Edits use top-left pixel coordinates in the image at the time of each operation.
/// Only the original, the current raster, and a small command history are retained.
struct PinEditorDocument {
    private let original: CGImage
    private(set) var image: CGImage
    private var history: [PinEdit] = []
    private var undone: [PinEdit] = []

    init(image: CGImage) {
        original = image
        self.image = image
    }

    var canUndo: Bool { !history.isEmpty }
    var canRedo: Bool { !undone.isEmpty }

    @discardableResult
    mutating func apply(_ tool: PinEditorTool, from: CGPoint, to: CGPoint) -> Bool {
        apply(PinEdit(tool, from: from, to: to, image: image))
    }

    @discardableResult
    mutating func apply(_ operation: PinEdit?) -> Bool {
        guard let operation, let result = operation.render(on: image) else { return false }
        image = result
        history.append(operation)
        undone.removeAll()
        return true
    }

    @discardableResult
    mutating func undo() -> Bool {
        guard let removed = history.last else { return false }
        var raster = original
        for operation in history.dropLast() {
            guard let next = operation.render(on: raster) else { return false }
            raster = next
        }
        image = raster
        history.removeLast()
        undone.append(removed)
        return true
    }

    @discardableResult
    mutating func redo() -> Bool {
        guard let operation = undone.last, let result = operation.render(on: image) else { return false }
        image = result
        history.append(operation)
        undone.removeLast()
        return true
    }
}

struct PinEdit {
    let tool: PinEditorTool
    let from: CGPoint
    let to: CGPoint
    let rect: CGRect
    let lineWidth: CGFloat

    private let points: [CGPoint]
    private let text: String

    init?(_ tool: PinEditorTool, from: CGPoint, to: CGPoint, image: CGImage,
          points: [CGPoint] = [], text: String = "") {
        guard from.x.isFinite, from.y.isFinite, to.x.isFinite, to.y.isFinite else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        func clamp(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(0, p.x), w), y: min(max(0, p.y), h))
        }
        let a = clamp(from), b = clamp(to)
        let width = abs(a.x - b.x), height = abs(a.y - b.y)
        switch tool {
        case .pen:
            guard points.count >= 2, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        case .text:
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 256 else { return nil }
        case .arrow:
            guard hypot(width, height) >= 1 else { return nil }
        default:
            guard width >= 1, height >= 1 else { return nil }
        }
        self.tool = tool
        self.from = a
        self.to = b
        self.points = points.map(clamp)
        self.text = text
        rect = tool == .text ? CGRect(x: 0, y: 0, width: w, height: h) :
            CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: width, height: height).integral
        lineWidth = min(12, max(2, max(w, h) / 270))
    }

    private func context(for image: CGImage, width: Int, height: Int) -> CGContext? {
        let rgb = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                         bytesPerRow: 0, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    func render(on image: CGImage) -> CGImage? {
        let source = CGSize(width: image.width, height: image.height)
        let output = tool == .crop ? rect.size : source
        guard let g = context(for: image, width: Int(output.width), height: Int(output.height)) else { return nil }
        // A subimage alone can retain its parent's data provider. Always rasterize
        // crops into a fresh buffer containing only the visible pixels.
        let origin = tool == .crop ? CGPoint(x: -rect.minX, y: rect.maxY - source.height) : .zero
        g.interpolationQuality = .none
        g.setBlendMode(.copy)
        g.draw(image, in: CGRect(origin: origin, size: source))
        if tool == .mosaic {
            let block = max(10, lineWidth * 4)
            let w = max(1, Int(rect.width / block)), h = max(1, Int(rect.height / block))
            guard let region = image.cropping(to: rect),
                  let small = context(for: image, width: w, height: h) else { return nil }
            small.interpolationQuality = .high
            small.draw(region, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let compressed = small.makeImage() else { return nil }
            g.draw(compressed, in: CGRect(x: rect.minX, y: source.height - rect.maxY,
                                         width: rect.width, height: rect.height))
        } else if tool != .crop {
            g.setBlendMode(.normal)
            g.translateBy(x: 0, y: source.height)
            g.scaleBy(x: 1, y: -1)
            drawMark(in: g)
        }
        return g.makeImage()
    }

    /// Shared by the pointer preview and the final raster.
    func drawMark(in g: CGContext) {
        switch tool {
        case .crop, .mosaic: return
        case .mask:
            g.setShouldAntialias(false)
            g.setFillColor(gray: 0, alpha: 1)
            g.fill(rect)
        case .text:
            drawText(in: g)
        case .arrow, .rectangle, .pen:
            g.setStrokeColor(red: 1, green: 0.23, blue: 0.19, alpha: 1)
            g.setLineWidth(lineWidth)
            g.setLineCap(.round)
            g.setLineJoin(.round)
            if tool == .rectangle {
                g.stroke(rect)
            } else if tool == .pen {
                g.addLines(between: points)
                g.strokePath()
            } else {
                let dx = to.x - from.x, dy = to.y - from.y
                let length = hypot(dx, dy)
                let scale = min(length * 0.4, lineWidth * 4) / length
                let head = CGPoint(x: to.x - scale * dx, y: to.y - scale * dy)
                let tip = CGPoint(x: dy * scale * 0.56, y: dx * scale * 0.56)
                g.move(to: from)
                g.addLine(to: to)
                g.move(to: CGPoint(x: head.x + tip.x, y: head.y - tip.y))
                g.addLine(to: to)
                g.addLine(to: CGPoint(x: head.x - tip.x, y: head.y + tip.y))
                g.strokePath()
            }
        }
    }

    private func drawText(in g: CGContext) {
        let size = max(18, lineWidth * 6)
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let value = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                CGColor(red: 1, green: 0.23, blue: 0.19, alpha: 1),
            NSAttributedString.Key(kCTStrokeColorAttributeName as String): CGColor(gray: 1, alpha: 0.92),
            NSAttributedString.Key(kCTStrokeWidthAttributeName as String): -2
        ])
        let line = CTLineCreateWithAttributedString(value)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let height = ascent + descent
        // Shrink long annotations and move them back inside the image at its
        // right or lower edge. The same bounds apply to preview and export.
        let pad = size * 0.12
        let scale = min(1, rect.width / (width + 2 * pad), rect.height / (height + 2 * pad))
        let x = max(0, min(from.x, rect.width - (width + 2 * pad) * scale))
        let y = max(0, min(from.y, rect.height - (height + 2 * pad) * scale))
        g.saveGState()
        g.translateBy(x: x + pad * scale, y: y + (pad + ascent) * scale)
        g.scaleBy(x: scale, y: -scale)
        g.textMatrix = .identity
        g.textPosition = .zero
        CTLineDraw(line, g)
        g.restoreGState()
    }
}
