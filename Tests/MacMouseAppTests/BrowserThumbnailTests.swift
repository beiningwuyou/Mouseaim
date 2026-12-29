import AppKit
import XCTest
@testable import MacMouseApp

final class BrowserThumbnailTests: XCTestCase {
    private let tiles = [CGRect(x: 28, y: 58, width: 150, height: 212),
                         CGRect(x: 186, y: 58, width: 150, height: 126),
                         CGRect(x: 344, y: 58, width: 150, height: 124)]

    private func grid(scale: CGFloat = 1, dark: Bool = false, tiles: [CGRect]) throws -> CGImage {
        let width = Int(540 * scale), height = Int(330 * scale)
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.translateBy(x: 0, y: CGFloat(height))
        bitmap.scaleBy(x: scale, y: -scale)
        bitmap.setFillColor(gray: dark ? 0.12 : 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 540, height: 330))
        for rect in tiles {
            // Synthetic textured tiles, without screenshots or actual page data.
            bitmap.saveGState()
            bitmap.clip(to: rect)
            for y in stride(from: rect.minY, to: rect.maxY, by: 11) {
                for x in stride(from: rect.minX, to: rect.maxX, by: 12) {
                    bitmap.setFillColor(red: (x / 90).truncatingRemainder(dividingBy: 0.9), green: 0.55,
                                        blue: (y / 80).truncatingRemainder(dividingBy: 0.9), alpha: 1)
                    bitmap.fill(CGRect(x: x, y: y, width: 12, height: 11))
                }
            }
            bitmap.restoreGState()
            bitmap.setFillColor(gray: dark ? 0.91 : 0.12, alpha: 1)
            bitmap.fill(CGRect(x: rect.minX, y: rect.maxY + 5, width: rect.width - 8, height: 12))
        }
        return try XCTUnwrap(bitmap.makeImage())
    }

    func testFindsOnlyPointedTileOnLightAndDarkGridsAtDifferentScales() throws {
        for scale: CGFloat in [0.75, 1, 2, 4] {
            for dark in [true, false] {
                let image = try grid(scale: scale, dark: dark, tiles: tiles)
                for rect in tiles {
                    let point = CGPoint(x: rect.midX * scale, y: rect.midY * scale)
                    let area = try XCTUnwrap(BrowserThumbnail.bounds(in: image, at: point))
                    XCTAssertEqual(area.minX, rect.minX * scale, accuracy: 2)
                    XCTAssertEqual(area.minY, rect.minY * scale, accuracy: 2)
                    XCTAssertEqual(area.maxX, rect.maxX * scale, accuracy: 2)
                    XCTAssertEqual(area.maxY, rect.maxY * scale, accuracy: 2)
                }
            }
        }
    }

    func testScreenPointsProduceOnlyTheIndicatedRetinaPNG() throws {
        let image = try grid(scale: 2, tiles: tiles)
        let area = CGRect(x: -1200, y: 270, width: 540, height: 330)
        let tile = tiles[1]
        let point = CGPoint(x: area.minX + tile.midX, y: area.minY + tile.midY)
        let data = try XCTUnwrap(RegionCapture.thumbnailPNG(in: image, area: area, at: point))
        let png = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual(png.pixelsWide, 300)
        XCTAssertEqual(png.pixelsHigh, 252)
        XCTAssertNil(try RegionCapture.thumbnailPNG(in: image, area: area, at: .zero))
    }

    func testSkipsCaptionGutterAndBackground() throws {
        let image = try grid(tiles: tiles)
        for point in [CGPoint(x: 90, y: 280), CGPoint(x: 182, y: 190), CGPoint(x: 329, y: 21),
                      CGPoint(x: 540, y: 70), CGPoint(x: CGFloat.nan, y: 150)] {
            XCTAssertNil(BrowserThumbnail.bounds(in: image, at: point))
        }
    }

    func testSkipsToolbarIconsCroppedEdgesAndPageSizedRegions() throws {
        for tile in [CGRect(x: 20, y: 5, width: 28, height: 28),
                     CGRect(x: 0, y: 30, width: 180, height: 136),
                     CGRect(x: 25, y: 20, width: 480, height: 280)] {
            for scale: CGFloat in [1, 2, 4] {
                let image = try grid(scale: scale, tiles: [tile])
                let point = CGPoint(x: tile.midX * scale, y: tile.midY * scale)
                XCTAssertNil(BrowserThumbnail.bounds(in: image, at: point))
            }
        }
    }
}
