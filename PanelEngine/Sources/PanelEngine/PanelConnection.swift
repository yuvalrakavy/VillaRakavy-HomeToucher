import Foundation
import Network
import Synchronization

public enum ConnectionError: Error, Equatable {
    case refused
    case timedOut
    case closed
    case failed(String)
}

/// Resumes a continuation once, whichever of several events comes first.
final class Once<T: Sendable>: Sendable {
    private let continuation: Mutex<CheckedContinuation<T, any Error>?>
    init(_ continuation: CheckedContinuation<T, any Error>) { self.continuation = Mutex(continuation) }

    @discardableResult
    func resume(_ result: Result<T, any Error>) -> Bool {
        let waiting = continuation.withLock { c in
            defer { c = nil }
            return c
        }
        waiting?.resume(with: result)
        return waiting != nil
    }
}

extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

/// A TCP connection to a panel's port.
final class PanelConnection: Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "PanelConnection")
    private let viable = Mutex(true)

    init(_ address: HostPort) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        // Notice a connection that died silently within about half a minute.
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 15
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 4
        connection = NWConnection(host: NWEndpoint.Host(address.host),
                                  port: NWEndpoint.Port(rawValue: address.port) ?? .any,
                                  using: NWParameters(tls: nil, tcp: tcp))
    }

    func open(timeout: Duration) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                let once = Once(c)
                connection.stateUpdateHandler = { [connection] state in
                    switch state {
                    case .ready:
                        once.resume(.success(()))
                    case .waiting(.posix(.ECONNREFUSED)):
                        // The framework would wait for a network change. Here it means "not listening yet".
                        if once.resume(.failure(ConnectionError.refused)) { connection.cancel() }
                    case .failed(let error):
                        once.resume(.failure(ConnectionError.failed("\(error)")))
                        connection.cancel()
                    case .cancelled:
                        once.resume(.failure(ConnectionError.closed))
                    default:
                        break
                    }
                }
                connection.viabilityUpdateHandler = { [weak self] viable in self?.viabilityChanged(viable) }
                guard !Task.isCancelled else {
                    once.resume(.failure(ConnectionError.closed))
                    return
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + timeout.seconds) { [connection] in
                    if once.resume(.failure(ConnectionError.timedOut)) { connection.cancel() }
                }
            }
        } onCancel: {
            close()
        }
    }

    /// The network under the connection went away, for example Wi-Fi. Give it a moment to return.
    private func viabilityChanged(_ isViable: Bool) {
        viable.withLock { $0 = isViable }
        guard !isViable else { return }
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            if let self, !self.viable.withLock({ $0 }) { self.close() }
        }
    }

    /// The next bytes, at least one. Throws when the connection ends.
    func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { c in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, _, error in
                if let data, !data.isEmpty {
                    c.resume(returning: data)
                } else {
                    c.resume(throwing: error.map { ConnectionError.failed("\($0)") } ?? ConnectionError.closed)
                }
            }
        }
    }

    /// Sends in call order. A failure shows up in `receive`, because the connection ends.
    func send(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { [connection] error in
            if error != nil { connection.cancel() }
        })
    }

    /// Ends the connection. Anything not yet handed to the network is lost.
    func close() { connection.cancel() }

    /// Sends a last message, then ends the connection. A dead network delays that by half a second at most.
    func close(after last: Data) {
        connection.send(content: last, completion: .contentProcessed { [connection] _ in connection.cancel() })
        queue.asyncAfter(deadline: .now() + 0.5) { [connection] in connection.cancel() }
    }
}
