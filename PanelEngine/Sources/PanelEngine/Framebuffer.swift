import CoreGraphics
import Foundation

/// The panel's picture. Pixels are stored red first, as Core Graphics draws them.
final class Framebuffer {
    let width: Int
    let height: Int
    private let pixels: UnsafeMutablePointer<UInt32>

    /// More than the largest screens have (6K: 20.4 million), at 4 bytes each.
    static let maxPixels = 24 * 1024 * 1024

    init?(width: Int, height: Int) {
        guard width > 0, height > 0, width * height <= Self.maxPixels else { return nil }
        self.width = width
        self.height = height
        pixels = .allocate(capacity: width * height)
        pixels.initialize(repeating: 0, count: width * height)
    }

    deinit { pixels.deallocate() }

    subscript(x: Int, y: Int) -> UInt32 { pixels[y * width + x] }

    /// Parts outside the picture are ignored.
    func fill(x: Int, y: Int, width w: Int, height h: Int, color: UInt32) {
        let left = max(0, x), right = min(width, x + w)
        let top = max(0, y), bottom = min(height, y + h)
        guard left < right, top < bottom else { return }
        for row in top..<bottom {
            (pixels + row * width + left).update(repeating: color, count: right - left)
        }
    }

    /// Writes one row of server pixels. The caller has checked that it lies inside the picture.
    func copyRow(x: Int, y: Int, count: Int, from source: UnsafeRawPointer, format: PixelLayout) {
        precondition(x >= 0 && y >= 0 && y < height && x + count <= width)
        let row = pixels + y * width + x
        for i in 0..<count {
            row[i] = format.convert(source.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))
        }
    }

    /// A copy that stays valid while decoding continues.
    func makeImage() -> CGImage? {
        let data = Data(bytes: pixels, count: width * height * 4)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// Where the colours sit in a server pixel. Pixels are always 32-bit little-endian: both servers send them
/// so, and the legacy server swaps the two size fields that would say it (24 bits per pixel, depth 32).
struct PixelLayout {
    let redShift, greenShift, blueShift: UInt32

    /// Reads the 16-byte pixel format of the RFB handshake.
    init(_ buffer: inout ByteBuffer) {
        buffer.skip(10)     // sizes, flags and the maximum of each colour, always 255
        redShift = UInt32(buffer.u8() & 31)
        greenShift = UInt32(buffer.u8() & 31)
        blueShift = UInt32(buffer.u8() & 31)
        buffer.skip(3)
    }

    @inline(__always) func convert(_ p: UInt32) -> UInt32 {
        ((p >> blueShift) & 0xff) << 16 | ((p >> greenShift) & 0xff) << 8 | ((p >> redShift) & 0xff)
    }
}
