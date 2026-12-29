import CoreGraphics

/// Last resort for a web image covered by a hover control. All coordinates
/// are top-left pixels in a caller-provided crop of the verified web viewport.
/// Accept only a textured tile with four visible, matching neutral gutters.
enum BrowserThumbnail {
    nonisolated static func bounds(in image: CGImage, at point: CGPoint) -> CGRect? {
        let w = image.width, h = image.height
        guard w >= 64, h >= 64, point.x.isFinite, point.y.isFinite,
              point.x >= 0, point.x < CGFloat(w), point.y >= 0, point.y < CGFloat(h) else { return nil }
        let factor = min(1, 1800 / Double(max(w, h)))
        let width = Int((Double(w) * factor).rounded()), height = Int((Double(h) * factor).rounded())
        guard min(width, height) >= 64,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: width, height: height,
                                    bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                        CGBitmapInfo.byteOrder32Big.rawValue),
              let data = bitmap.data else { return nil }
        bitmap.interpolationQuality = .low
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let sx = Double(w) / Double(width), sy = Double(h) / Double(height)
        let grid = Grid(bytes: data.assumingMemoryBound(to: UInt8.self), width: width, height: height)
        let tile = withExtendedLifetime(bitmap) { grid.find(x: Int(point.x / sx), y: Int(point.y / sy)) }
        guard let rect = tile else { return nil }
        let left = (rect.minX * sx).rounded(.up), top = (rect.minY * sy).rounded(.up)
        let result = CGRect(x: left, y: top, width: (rect.maxX * sx).rounded(.down) - left,
                            height: (rect.maxY * sy).rounded(.down) - top)
        return result.contains(point) ? result : nil
    }

    private struct Grid {
        let bytes: UnsafePointer<UInt8>
        let width: Int
        let height: Int

        func find(x: Int, y: Int) -> CGRect? {
            guard (0..<width).contains(x), (0..<height).contains(y) else { return nil }
            // Estimate the page background, not the colour under the pointer.
            // Ignore non-neutral pixels and require a common light or dark tone.
            var tones = [Int](repeating: 0, count: 256)
            let strideLength = max(1, max(width, height) / 300)
            var samples = 0
            for row in stride(from: 0, to: height, by: strideLength) {
                for col in stride(from: 0, to: width, by: strideLength) {
                    let i = (row * width + col) * 4
                    let r = Int(bytes[i]), g = Int(bytes[i + 1]), b = Int(bytes[i + 2])
                    samples += 1
                    guard bytes[i + 3] == 255, max(r, g, b) - min(r, g, b) <= 18 else { continue }
                    let tone = (r + g + b) / 3
                    if tone <= 90 || tone >= 180 { tones[tone] += 1 }
                }
            }
            guard let background = tones.indices.max(by: { tones[$0] < tones[$1] }),
                  tones[background] * 40 >= samples else { return nil }

            func blank(_ col: Int, _ row: Int) -> Bool {
                let i = (row * width + col) * 4
                return bytes[i + 3] == 255 && abs(Int(bytes[i]) - background) <= 14
                    && abs(Int(bytes[i + 1]) - background) <= 14 && abs(Int(bytes[i + 2]) - background) <= 14
            }
            // Probe across a strip so isolated light streaks or a cursor can't
            // split a single image. Two consecutive clear lines form a gutter.
            let radius = max(8, min(22, min(width, height) / 45))
            func limit(dx: Int, dy: Int) -> Int? {
                var priorClear = false
                let horizontal = dx != 0
                let start = horizontal ? x : y
                let end = horizontal ? width : height
                let cross = horizontal ? y : x
                let low = max(0, cross - radius)
                let high = min((horizontal ? height : width) - 1, cross + radius)
                let sign = dx + dy
                for n in stride(from: start, to: sign > 0 ? end : -1, by: sign) {
                    var clear = 0
                    for c in low...high where horizontal ? blank(n, c) : blank(c, n) { clear += 1 }
                    let enough = clear * 5 >= (high - low + 1) * 4
                    if priorClear && enough { return sign > 0 ? n - 1 : n + 2 }
                    priorClear = enough
                }
                return nil
            }
            guard let left = limit(dx: -1, dy: 0), let right = limit(dx: 1, dy: 0),
                  let top = limit(dx: 0, dy: -1), let bottom = limit(dx: 0, dy: 1) else { return nil }
            let w = right - left, h = bottom - top
            // Scale with the sampled viewport to reject toolbar icons and
            // the little preview images in search chips even at Retina scale.
            let minimumSide = max(46, max(width, height) / 18)
            guard min(w, h) >= minimumSide, max(w, h) <= 4 * min(w, h),
                  w * h * 2 <= width * height, left < x, x < right - 1, top < y, y < bottom - 1 else { return nil }

            // Confirm the full border. A narrow strip of text or a gutter
            // continuing through a grid must not become a page-sized crop.
            func edge(_ start: Int, _ end: Int, _ outside: Int, _ inside: Int, vertical: Bool) -> Bool {
                var clear = 0, ink = 0
                for k in start..<end {
                    if vertical ? blank(outside, k) : blank(k, outside) { clear += 1 }
                    if vertical ? !blank(inside, k) : !blank(k, inside) { ink += 1 }
                }
                return clear * 5 >= (end - start) * 4 && ink * 2 >= end - start
            }
            guard edge(top, bottom, left - 2, left + 3, vertical: true),
                  edge(top, bottom, right + 1, right - 4, vertical: true),
                  edge(left, right, top - 2, top + 3, vertical: false),
                  edge(left, right, bottom + 1, bottom - 4, vertical: false) else { return nil }

            var colours = Set<Int>()
            var ink = 0
            for row in 0..<20 {
                let cy = top + (2 * row + 1) * h / 40
                for col in 0..<20 {
                    let cx = left + (2 * col + 1) * w / 40
                    let i = (cy * width + cx) * 4
                    guard bytes[i + 3] == 255 else { return nil }
                    if blank(cx, cy) { continue }
                    ink += 1
                    colours.insert((Int(bytes[i]) >> 4) * 256 + (Int(bytes[i + 1]) >> 4) * 16
                                   + (Int(bytes[i + 2]) >> 4))
                }
            }
            guard ink >= 290, colours.count >= 12 else { return nil }
            return CGRect(x: left, y: top, width: w, height: h)
        }
    }
}
