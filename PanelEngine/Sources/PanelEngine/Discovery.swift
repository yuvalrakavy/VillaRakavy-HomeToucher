import Foundation
import Network

/// A HomeTouch server announced on the local network.
public struct Zone: Sendable, Hashable, Identifiable {
    public var name: String
    public var endpoint: NWEndpoint
    public var latitude: Double?
    public var longitude: Double?
    public var id: String { name }

    public init(name: String, endpoint: NWEndpoint, latitude: Double? = nil, longitude: Double? = nil) {
        self.name = name
        self.endpoint = endpoint
        self.latitude = latitude
        self.longitude = longitude
    }
}

public protocol ZoneDirectory: Sendable {
    /// The zones known so far, sent again whenever they change, until the caller stops listening.
    func zones() -> AsyncStream<[Zone]>
}

public struct BonjourZones: ZoneDirectory {
    public init() {}

    public func zones() -> AsyncStream<[Zone]> {
        AsyncStream { out in
            let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_HtVncConf._udp", domain: nil), using: .udp)
            browser.browseResultsChangedHandler = { results, _ in
                out.yield(results.compactMap(Self.zone).sorted { $0.name < $1.name })
            }
            out.onTermination = { _ in browser.cancel() }
            browser.start(queue: DispatchQueue(label: "BonjourZones"))
        }
    }

    private static func zone(_ result: NWBrowser.Result) -> Zone? {
        guard case .service(let name, _, _, _) = result.endpoint else { return nil }
        var zone = Zone(name: name, endpoint: result.endpoint)
        if case .bonjour(let record) = result.metadata {
            zone.latitude = record["latitude"].flatMap(Double.init)
            zone.longitude = record["longitude"].flatMap(Double.init)
        }
        return zone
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
    /// The announcement that led there, if there was one.
    var zone: Zone?
}

enum Discovery {
    /// When the query is sent, in seconds. Datagrams get lost, and asking again is harmless.
    private static let sendTimes = [0, 0.4, 1, 2, 3]

    /// Asks a server where this panel is served. Nil when there is no usable answer in time.
    static func ask(_ endpoint: NWEndpoint, for panel: PanelDescription, ipv4Only: Bool = false,
                    timeout: Duration) async -> DiscoveryReply? {
        let parameters = NWParameters.udp
        if ipv4Only, let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        let connection = NWConnection(to: endpoint, using: parameters)
        let queue = DispatchQueue(label: "Discovery")
        let query = panel.query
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
                once.resume(.success(DiscoveryReply(panel: panel, manager: remoteAddress(of: connection))))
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
