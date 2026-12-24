import dnssd
import Foundation
import Network

/// A HomeTouch server announced on the local network.
public struct Zone: Sendable, Hashable, Identifiable {
    public var name: String
    public var endpoint: NWEndpoint
    public var latitude: Double?
    public var longitude: Double?
    /// The server says that it is for tests.
    public var isTest: Bool
    public var id: String { name }

    public init(name: String, endpoint: NWEndpoint, latitude: Double? = nil, longitude: Double? = nil,
                isTest: Bool = false) {
        self.name = name
        self.endpoint = endpoint
        self.latitude = latitude
        self.longitude = longitude
        self.isTest = isTest
    }
}

extension Zone {
    /// Reads what a server announces about itself. A server that says nothing about tests is a real house.
    init(name: String, endpoint: NWEndpoint, record: [String: String]) {
        /// Nil for what is no place on Earth. That includes "nan" and "inf", which could not be saved.
        func degrees(_ field: String, limit: Double) -> Double? {
            record[field].flatMap(Double.init).flatMap { abs($0) <= limit ? $0 : nil }
        }
        self.init(name: name, endpoint: endpoint, latitude: degrees("latitude", limit: 90),
                  longitude: degrees("longitude", limit: 180), isTest: record["Test"]?.lowercased() == "true")
    }
}

public protocol ZoneDirectory: Sendable {
    /// The zones known so far, sent again whenever they change, until the caller stops listening.
    func zones() -> AsyncStream<[Zone]>
}

public struct BonjourZones: ZoneDirectory {
    public init() {}

    public func zones() -> AsyncStream<[Zone]> {
        browse { out, state in if case .found(let zones) = state { out.yield(zones) } }
    }

    public enum State: Sendable, Equatable {
        case found([Zone])
        /// This app may not use the local network. The user can change that in the Settings app.
        case notAllowed
    }

    /// Like `zones`, and also tells when iOS does not let this app look for them.
    public func states() -> AsyncStream<State> {
        browse { out, state in out.yield(state) }
    }

    private func browse<T>(_ report: @escaping @Sendable (AsyncStream<T>.Continuation, State) -> Void) -> AsyncStream<T> {
        AsyncStream { out in
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_HtVncConf._udp", domain: nil), using: .udp)
            browser.browseResultsChangedHandler = { results, _ in
                report(out, .found(results.compactMap(Self.zone).sorted { $0.name < $1.name }))
            }
            browser.stateUpdateHandler = { state in
                switch state {
                case .waiting(.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))),
                     .failed(.dns(DNSServiceErrorType(kDNSServiceErr_PolicyDenied))):
                    report(out, .notAllowed)
                default:
                    break
                }
            }
            out.onTermination = { _ in browser.cancel() }
            browser.start(queue: DispatchQueue(label: "BonjourZones"))
        }
    }

    private static func zone(_ result: NWBrowser.Result) -> Zone? {
        guard case .service(let name, _, _, _) = result.endpoint else { return nil }
        // An empty record is reported as no record.
        let record = if case .bonjour(let record) = result.metadata { record.dictionary } else { [String: String]() }
        return Zone(name: name, endpoint: result.endpoint, record: record)
    }
}

extension ZoneDirectory {
    /// Waits for the zone with this very name, however many others are found first.
    func find(_ name: String) async -> Zone? {
        for await list in zones() {
            if let zone = list.first(where: { $0.name == name }) { return zone }
        }
        return nil
    }
}

struct DiscoveryReply: Sendable, Equatable {
    /// Where this panel is served.
    var panel: HostPort
    /// The numeric address that answered, worth remembering.
    var manager: HostPort?
    /// The name of the house that answered. Nil from a server that does not say it.
    var domain: String?
    /// The announcement that led there, if there was one.
    var zone: Zone?
}

enum Discovery {
    /// When the query is sent, in seconds. Datagrams get lost, and asking again is harmless.
    private static let sendTimes = [0, 0.4, 1, 2, 3]

    /// Asks a server where this panel is served. Nil when there is no usable answer in time.
    static func ask(_ endpoint: NWEndpoint, query: Data, ipv4Only: Bool = false,
                    timeout: Duration) async -> DiscoveryReply? {
        let end = ContinuousClock.now + timeout
        guard let server = await numericAddress(of: endpoint, ipv4Only: ipv4Only, timeout: timeout),
              let socket = QuerySocket(to: server) else { return nil }
        return await socket.ask(query, at: sendTimes, timeout: end - .now)
    }

    /// Finds the numeric address of an announced server.
    private static func numericAddress(of endpoint: NWEndpoint, ipv4Only: Bool, timeout: Duration) async -> HostPort? {
        let parameters = NWParameters.udp
        if ipv4Only, let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        let connection = NWConnection(to: endpoint, using: parameters)
        let queue = DispatchQueue(label: "Discovery")
        defer { connection.cancel() }

        return try? await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<HostPort, any Error>) in
                let once = Once(c)
                connection.stateUpdateHandler = { [weak connection] state in
                    switch state {
                    case .ready:
                        if case .hostPort(let host, let port)? = connection?.currentPath?.remoteEndpoint {
                            once.resume(.success(HostPort(host: "\(host)", port: port.rawValue)))
                        } else {
                            once.resume(.failure(ConnectionError.closed))
                        }
                    case .failed(let error): once.resume(.failure(error))
                    case .cancelled: once.resume(.failure(ConnectionError.closed))
                    default: break
                    }
                }
                guard !Task.isCancelled else {
                    once.resume(.failure(ConnectionError.closed))
                    return
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + timeout.seconds) {
                    once.resume(.failure(ConnectionError.timedOut))
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }
}

/// Asks at one address and takes the answer from any address, as long as it comes from the port that was asked.
/// A computer that is on both Ethernet and Wi-Fi may answer from its other address, and NWConnection drops that.
private final class QuerySocket: Sendable {
    private let server: HostPort
    private let address: Data
    private let descriptor: Int32
    private let source: any DispatchSourceRead
    private let queue = DispatchQueue(label: "QuerySocket")

    init?(to server: HostPort) {
        // "10.0.0.1%en0": the interface is needed for a link-local IPv6 address, and not understood for IPv4.
        let isIPv6 = server.host.contains(":")
        let host = isIPv6 ? server.host : String(server.host.prefix { $0 != "%" })
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_socktype = SOCK_DGRAM
        var found: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(server.port), &hints, &found) == 0, let info = found?.pointee else { return nil }
        defer { freeaddrinfo(found) }
        address = Data(bytes: info.ai_addr, count: Int(info.ai_addrlen))
        descriptor = socket(info.ai_family, SOCK_DGRAM, 0)
        guard descriptor >= 0 else { return nil }
        _ = fcntl(descriptor, F_SETFL, O_NONBLOCK)
        // Worth remembering without the interface, which is only valid here and now.
        self.server = HostPort(host: String(server.host.prefix { $0 != "%" }), port: server.port)
        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
    }

    /// Call it once: the socket is closed at the end.
    func ask(_ query: Data, at times: [Double], timeout: Duration) async -> DiscoveryReply? {
        defer { source.cancel() }
        return try? await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<DiscoveryReply, any Error>) in
                let once = Once(c)
                source.setEventHandler { [self] in
                    if let result = read() { once.resume(result) }
                }
                source.setCancelHandler { [descriptor] in
                    close(descriptor)
                    once.resume(.failure(ConnectionError.closed))
                }
                // Also after a cancellation: only an active source calls its cancel handler.
                source.activate()
                for time in times where time < timeout.seconds {
                    queue.asyncAfter(deadline: .now() + time) { [self] in send(query) }
                }
                queue.asyncAfter(deadline: .now() + max(0, timeout.seconds)) {
                    once.resume(.failure(ConnectionError.timedOut))
                }
            }
        } onCancel: {
            source.cancel()
        }
    }

    private func send(_ query: Data) {
        // The descriptor may belong to someone else after the end.
        guard !source.isCancelled else { return }
        query.withUnsafeBytes { bytes in
            address.withUnsafeBytes { address in
                // A failure is like a lost datagram: the query is sent again.
                _ = sendto(descriptor, bytes.baseAddress, bytes.count, 0,
                           address.baseAddress?.assumingMemoryBound(to: sockaddr.self), socklen_t(address.count))
            }
        }
    }

    /// Nil when what came is not an answer.
    private func read() -> Result<DiscoveryReply, any Error>? {
        var bytes = [UInt8](repeating: 0, count: 65536)
        var sender = [UInt8](repeating: 0, count: MemoryLayout<sockaddr_storage>.size)
        var size = socklen_t(sender.count)
        let count = sender.withUnsafeMutableBytes { sender in
            recvfrom(descriptor, &bytes, bytes.count, 0, sender.baseAddress?.assumingMemoryBound(to: sockaddr.self), &size)
        }
        // The port has the same place in an IPv4 and an IPv6 address.
        guard count > 0, Data(sender[2..<4]) == Data(address.dropFirst(2).prefix(2)) else { return nil }
        let data = Data(bytes.prefix(count))
        let domain = Properties.unpack(data)["Domain"]
        if let panel = Properties.serverAddress(in: data) {
            return .success(DiscoveryReply(panel: panel, manager: server, domain: domain))
        }
        // Another house than the query asked for: it says its name and nothing else.
        return domain == nil ? nil : .failure(ConnectionError.refused)
    }
}
