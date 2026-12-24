import Foundation
@testable import PanelEngine

/// A discovery server on a computer with two addresses in the network. It is asked at one, and the system
/// sends its answers from the other.
final class TwoAddressServer: Sendable {
    let address: HostPort
    private let listening: Int32
    private let answering: Int32

    /// An IPv4 address of this computer besides 127.0.0.1.
    static let otherAddress: String? = {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var next = list
        while let item = next?.pointee {
            next = item.ifa_next
            guard let address = item.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  item.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0 else { continue }
            return address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { String(cString: inet_ntoa($0.pointee.sin_addr)) }
        }
        return nil
    }()

    /// With `anotherPort` the answer comes from a port that was not asked.
    init(answer: Data, anotherPort: Bool = false) throws {
        let (listening, port) = try Self.bound("127.0.0.1", 0)
        let (answering, _) = try Self.bound(Self.otherAddress ?? "127.0.0.1", anotherPort ? 0 : port)
        (self.listening, self.answering) = (listening, answering)
        address = HostPort(host: "127.0.0.1", port: port)
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: 2048)
            var sender = sockaddr()
            while true {
                var size = socklen_t(MemoryLayout<sockaddr>.size)
                guard recvfrom(listening, &buffer, buffer.count, 0, &sender, &size) > 0 else { return }
                _ = answer.withUnsafeBytes { sendto(answering, $0.baseAddress, $0.count, 0, &sender, size) }
            }
        }
    }

    func stop() {
        shutdown(listening, SHUT_RDWR)
        close(listening)
        close(answering)
    }

    private static func bound(_ host: String, _ port: UInt16) throws -> (Int32, UInt16) {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        var address = sockaddr_in()
        address.sin_len = UInt8(size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr(host)
        let isBound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
            }
        }
        guard isBound else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return (fd, UInt16(bigEndian: address.sin_port))
    }
}
