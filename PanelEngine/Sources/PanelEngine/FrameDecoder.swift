import CoreGraphics
import Foundation

enum FrameError: Error, Equatable {
    case outsidePicture
    case unsupportedEncoding(Int32)
}

/// Decodes one frame update as its bytes arrive. The same code reads live updates and cached ones.
struct FrameDecoder {
    private struct Rectangle {
        var x, y, width, height: Int
        var hextile: Bool
        /// The next tile (Hextile) or row (Raw).
        var next = 0
        // Hextile colours carry over from tile to tile.
        var background: UInt32 = 0
        var foreground: UInt32 = 0
        var unitCount: Int { hextile ? ((width + 15) / 16) * ((height + 15) / 16) : (width > 0 ? height : 0) }
    }

    let layout: PixelLayout
    private var remaining: Int?
    private var current: Rectangle?
    private(set) var changed = CGRect.null

    init(layout: PixelLayout) { self.layout = layout }

    /// Consumes what it can, from the byte after the message type.
    /// Returns true when the update is complete, false when it needs more bytes.
    mutating func decode(_ buffer: inout ByteBuffer, into picture: Framebuffer) throws -> Bool {
        if remaining == nil {
            guard buffer.count >= 3 else { return false }
            buffer.skip(1)
            remaining = Int(buffer.u16())
        }
        while true {
            if var rect = current {
                while rect.next < rect.unitCount {
                    let complete = rect.hextile ? tile(&rect, &buffer, picture) : row(&rect, &buffer, picture)
                    guard complete else {
                        current = rect
                        return false
                    }
                    rect.next += 1
                }
                changed = changed.union(CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height))
                current = nil
            }
            guard remaining! > 0 else { return true }
            guard buffer.count >= 12 else { return false }
            let x = Int(buffer.u16()), y = Int(buffer.u16()), w = Int(buffer.u16()), h = Int(buffer.u16())
            let encoding = Int32(bitPattern: buffer.u32())
            guard x + w <= picture.width, y + h <= picture.height else { throw FrameError.outsidePicture }
            guard encoding == 0 || encoding == 5 else { throw FrameError.unsupportedEncoding(encoding) }
            current = Rectangle(x: x, y: y, width: w, height: h, hextile: encoding == 5)
            remaining! -= 1
        }
    }

    private func row(_ rect: inout Rectangle, _ buffer: inout ByteBuffer, _ picture: Framebuffer) -> Bool {
        guard buffer.count >= rect.width * 4 else { return false }
        let (x, y, count) = (rect.x, rect.y + rect.next, rect.width)
        buffer.consume(count * 4) { picture.copyRow(x: x, y: y, count: count, from: $0, format: layout) }
        return true
    }

    private func tile(_ rect: inout Rectangle, _ buffer: inout ByteBuffer, _ picture: Framebuffer) -> Bool {
        let columns = (rect.width + 15) / 16
        let left = (rect.next % columns) * 16, top = (rect.next / columns) * 16
        let w = min(16, rect.width - left), h = min(16, rect.height - top)
        let x = rect.x + left, y = rect.y + top

        // Work out the tile's whole length first, so that it is consumed complete or not at all.
        guard buffer.count >= 1 else { return false }
        let flags = buffer.peek(0)
        if flags & 1 != 0 {
            guard buffer.count >= 1 + w * h * 4 else { return false }
            buffer.skip(1)
            buffer.consume(w * h * 4) { source in
                for line in 0..<h {
                    picture.copyRow(x: x, y: y + line, count: w, from: source + line * w * 4, format: layout)
                }
            }
            return true
        }
        var length = 1 + (flags & 2 != 0 ? 4 : 0) + (flags & 4 != 0 ? 4 : 0)
        var pieces = 0
        let colored = flags & 16 != 0
        if flags & 8 != 0 {
            guard buffer.count > length else { return false }
            pieces = Int(buffer.peek(length))
            length += 1 + pieces * (colored ? 6 : 2)
        }
        guard buffer.count >= length else { return false }

        buffer.consume(length) { start in
            var p = start + 1
            func color() -> UInt32 {
                defer { p += 4 }
                return layout.convert(p.loadUnaligned(as: UInt32.self))
            }
            if flags & 2 != 0 { rect.background = color() }
            if flags & 4 != 0 { rect.foreground = color() }
            if flags & 8 != 0 { p += 1 }
            picture.fill(x: x, y: y, width: w, height: h, color: rect.background)
            for _ in 0..<pieces {
                let c = colored ? color() : rect.foreground
                let position = p.load(as: UInt8.self), size = (p + 1).load(as: UInt8.self)
                p += 2
                let dx = Int(position >> 4), dy = Int(position & 15)
                // Kept inside its own tile, whatever the server says.
                picture.fill(x: x + dx, y: y + dy,
                             width: min(Int(size >> 4) + 1, w - dx), height: min(Int(size & 15) + 1, h - dy), color: c)
            }
        }
        return true
    }
}
