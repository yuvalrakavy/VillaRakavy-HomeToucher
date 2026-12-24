import Foundation

/// xxHash32 with seed 0: the hash the legacy server gives for a frame it offers from the cache.
func xxHash32(_ data: Data) -> UInt32 {
    let p1: UInt32 = 2654435761, p2: UInt32 = 2246822519, p3: UInt32 = 3266489917
    let p4: UInt32 = 668265263, p5: UInt32 = 374761393
    func rotl(_ v: UInt32, _ n: UInt32) -> UInt32 { v << n | v >> (32 - n) }

    return data.withUnsafeBytes { bytes in
        func word(_ i: Int) -> UInt32 { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
        var i = 0
        var h: UInt32
        if bytes.count >= 16 {
            var a = p1 &+ p2, b = p2, c: UInt32 = 0, d = 0 &- p1
            while i + 16 <= bytes.count {
                a = rotl(a &+ word(i) &* p2, 13) &* p1
                b = rotl(b &+ word(i + 4) &* p2, 13) &* p1
                c = rotl(c &+ word(i + 8) &* p2, 13) &* p1
                d = rotl(d &+ word(i + 12) &* p2, 13) &* p1
                i += 16
            }
            h = rotl(a, 1) &+ rotl(b, 7) &+ rotl(c, 12) &+ rotl(d, 18)
        } else {
            h = p5
        }
        h = h &+ UInt32(truncatingIfNeeded: bytes.count)
        while i + 4 <= bytes.count {
            h = rotl(h &+ word(i) &* p3, 17) &* p4
            i += 4
        }
        while i < bytes.count {
            h = rotl(h &+ UInt32(bytes[i]) &* p5, 11) &* p1
            i += 1
        }
        h = (h ^ (h >> 15)) &* p2
        h = (h ^ (h >> 13)) &* p3
        return h ^ (h >> 16)
    }
}
