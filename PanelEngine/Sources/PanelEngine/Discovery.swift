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
        self.init(name: name, endpoint: endpoint, latitude: record["latitude"].flatMap(Double.init),
                  longitude: record["longitude"].flatMap(Double.init), isTest: record["Test"]?.lowercased() == "true")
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
        let parameters = NWParameters.udp
        if ipv4Only, let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        let connection = NWConnection(to: endpoint, using: parameters)
        let queue = DispatchQueue(label: "Discovery")
        defer { connection.cancel() }

        return try? await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<DiscoveryReply, any Error>) in
                let once = Once(c)
                connection.stateUpdateHandler = { state in
                    switch state {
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
                receive(on: connection, once)
                for time in sendTimes where time < timeout.seconds {
                    queue.asyncAfter(deadline: .now() + time) {
                        connection.send(content: query, completion: .idempotent)
                    }
                }
                queue.asyncAfter(deadline: .now() + timeout.seconds) {
                    once.resume(.failure(ConnectionError.timedOut))
                }
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private static func receive(on connection: NWConnection, _ once: Once<DiscoveryReply>) {
        connection.receiveMessage { data, _, _, error in
            if let data, let panel = Properties.serverAddress(in: data) {
                once.resume(.success(DiscoveryReply(panel: panel, manager: remoteAddress(of: connection),
                                                    domain: Properties.unpack(data)["Domain"])))
            } else if let data, Properties.unpack(data)["Domain"] != nil {
                // Another house than the query asked for: it says its name and nothing else.
                once.resume(.failure(ConnectionError.refused))
            } else if let error {
                once.resume(.failure(error))
            } else {
                receive(on: connection, once)
            }
        }
    }

    private static func remoteAddress(of connection: NWConnection) -> HostPort? {
        guard case .hostPort(let host, let port)? = connection.currentPath?.remoteEndpoint else { return nil }
        // "10.0.0.1%en0": the interface is only valid here and now.
        let text = "\(host)".prefix { $0 != "%" }
        return HostPort(host: String(text), port: port.rawValue)
    }
}
