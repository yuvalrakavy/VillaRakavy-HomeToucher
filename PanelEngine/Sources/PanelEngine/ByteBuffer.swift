import Foundation

/// Bytes received and not yet consumed.
struct ByteBuffer {
    private var storage: [UInt8] = []
    private var head = 0

    init() {}
    init(_ data: Data) { storage = [UInt8](data) }

    var count: Int { storage.count - head }

    mutating func append(_ data: Data) {
        // Drop consumed bytes once they outweigh the rest, so a long session does not grow.
        if head > 0, head >= storage.count - head {
            storage.removeFirst(head)
            head = 0
        }
        storage.append(contentsOf: data)
    }

    /// The byte `offset` places ahead, without consuming it. The caller has checked `count`.
    func peek(_ offset: Int) -> UInt8 { storage[head + offset] }

    mutating func skip(_ n: Int) {
        precondition(n >= 0 && n <= count)
        head += n
    }

    /// Consumes `n` bytes and passes a pointer to them. The caller has checked `count`.
    mutating func consume<R>(_ n: Int, _ body: (UnsafeRawPointer) -> R) -> R {
        precondition(n > 0 && n <= count)
        defer { head += n }
        return storage.withUnsafeBytes { body($0.baseAddress! + head) }
    }

    mutating func data(_ n: Int) -> Data {
        n == 0 ? Data() : consume(n) { Data(bytes: $0, count: n) }
    }

    mutating func u8() -> UInt8 { consume(1) { $0.load(as: UInt8.self) } }
    mutating func u16() -> UInt16 { consume(2) { UInt16(bigEndian: $0.loadUnaligned(as: UInt16.self)) } }
    mutating func u32() -> UInt32 { consume(4) { UInt32(bigEndian: $0.loadUnaligned(as: UInt32.self)) } }
}

extension Data {
    mutating func put(_ v: UInt8) { append(v) }
    mutating func put(_ v: UInt16) { Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) } }
    mutating func put(_ v: UInt32) { Swift.withUnsafeBytes(of: v.bigEndian) { append(contentsOf: $0) } }
    mutating func put(_ v: Int32) { put(UInt32(bitPattern: v)) }
}
