import Accelerate
import Foundation

/// A single-frame fallback when ImageIO can only read WebP. Use one fixed
/// prefix table with 8-bit literals, no prediction, palette or backreferences.
/// The output is intentionally simple (4 bytes/pixel), not size-optimized.
/// https://developers.google.com/speed/webp/docs/webp_lossless_bitstream_specification
enum ClipboardExportWebP {
    // ImageIO rejects 16,384 even though that size fits the VP8L header.
    static let validDimensions = 1...16_383

    static func fileSize(width: Int, height: Int) -> Int {
        let size = 25 + prefixTable.count + width * height * 4
        return size + size % 2
    }

    static func encode(_ image: CGImage) throws -> Data {
        let width = image.width, height = image.height
        guard validDimensions.contains(width), validDimensions.contains(height) else {
            throw ClipboardExportError.webPDimensions
        }
        // VP8L stores straight (not premultiplied) 8-bit color channels.
        guard width <= ClipboardContent.maxPixels / height,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let format = vImage_CGImageFormat(
                bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
              ),
              let rgba = try? vImage_Buffer(cgImage: image, format: format)
        else { throw ClipboardExportError.invalidImage }
        defer { rgba.free() }

        // RIFF includes the final pad byte in its size, VP8L does not.
        let payloadSize = 5 + prefixTable.count + width * height * 4
        let total = fileSize(width: width, height: height)
        var data = Data(capacity: total)
        func writeWord(_ value: Int) {
            withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        writeWord(total - 8)
        data.append(contentsOf: "WEBPVP8L".utf8)
        writeWord(payloadSize)
        data.append(0x2F)
        writeWord((width - 1) | ((height - 1) << 14))
        data.append(contentsOf: prefixTable)
        let offset = data.count
        data.count = total
        data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            var alphaMask: UInt8 = 255
            var dest = offset
            for y in 0..<height {
                let row = rgba.data.advanced(by: y * rgba.rowBytes).assumingMemoryBound(to: UInt8.self)
                for x in stride(from: 0, to: width * 4, by: 4) {
                    // GRBA order. Canonical codes run MSB-first within the LSB-first stream.
                    bytes[dest] = reversed[Int(row[x + 1])]
                    bytes[dest + 1] = reversed[Int(row[x])]
                    bytes[dest + 2] = reversed[Int(row[x + 2])]
                    bytes[dest + 3] = reversed[Int(row[x + 3])]
                    alphaMask &= row[x + 3]
                    dest += 4
                }
            }
            if alphaMask != 255 { bytes[24] |= 0x10 } // alpha_is_used, header bit 28
        }
        return data
    }

    private static let reversed: [UInt8] = (0...255).map { value in
        var result: UInt8 = 0
        for bit in 0..<8 { result |= UInt8((value >> bit) & 1) << (7 - bit) }
        return result
    }

    // VP8L §6.2.1. A single code-length symbol (8) gives all 256 literals
    // the same width. Only green's alphabet also includes 24 length symbols.
    private static let prefixTable: [UInt8] = {
        var table: [UInt8] = []
        var bit = 0
        func write(_ value: Int, bits: Int) {
            for index in 0..<bits {
                if bit == 0 { table.append(0) }
                table[table.count - 1] |= UInt8((value >> index) & 1) << bit
                bit = (bit + 1) % 8
            }
        }
        write(0, bits: 3) // No transforms, color cache or spatial code groups.
        for channel in 0..<4 {
            // Include two extra zero lengths for green to align the pixels to a byte.
            let count = channel == 0 ? 14 : 12
            write(0, bits: 1) // Normal code.
            write(count - 4, bits: 4)
            // Symbol 8 is at index 11 of the format's code-length ordering.
            for i in 0..<count { write(i == 11 ? 1 : 0, bits: 3) }
            if channel == 0 {
                write(1, bits: 1) // Explicit maximum for green.
                write(3, bits: 3) // 2 + 2×3 = 8 bits.
                write(256 - 2, bits: 8)
            } else {
                write(0, bits: 1) // Default alphabet has exactly 256 symbols.
            }
        }
        write(1, bits: 4) // Unused distance code with a single symbol, 0.
        assert(bit == 0)
        return table
    }()
}
