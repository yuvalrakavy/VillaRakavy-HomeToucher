import CoreGraphics
import Foundation
import Network
import Synchronization
@testable import PanelEngine

/// A HomeTouch server for the tests: discovery over UDP and one panel over TCP, on free local ports.
final class FakeServer: Sendable {
    enum Kind: Sendable {
        /// Sends the panel's name, draws in the size of the latest query, offers cached frames.
        case legacy
        /// The Store after yuvalrakavy/Store#682 and #683: the name starts with the query's digest, and another digest restarts the panel.
        case digest
        /// Today's Store: always named "HomeTouch", and keeps the size it started with.
        case store
    }

    /// What a client sent after the handshake.
    enum Received: Equatable, Sendable {
        case encodings([Int32])
        case updateRequest(incremental: Bool, width: Int, height: Int)
        case pointer(down: Bool, x: Int, y: Int)
        case sendFrameData
        case api([String: String])
        case sound(request: UInt32, status: UInt8)
        case unknown(UInt8)
    }

    struct State {
        var width = 64
        var height = 48
        var name = "Test"
        var digest = ""
        /// The house's name in discovery replies. Today's servers do not send it.
        var domain: String?
        /// Whether a query for another house gets only this house's name.
        var refusesOthers = false
        var dropQueries = 0
        var silentDiscovery = false
        /// How long the panel's port stays closed after a size change.
        var restartDelay = 0.0
        /// Sent in reply to the first update request. Nil sends one picture in one colour.
        var firstMessage: Data?
        var queries: [[String: String]] = []
        var received: [Received] = []
        var connections: [NWConnection] = []
        var connectionCount = 0
        var listener: NWListener?
        var sendAfterVersion = Data()
    }

    let kind: Kind
    let state: Mutex<State>
    private let udp: NWListener
    private let queue = DispatchQueue(label: "FakeServer")
    private let port = Mutex<UInt16>(0)

    init(_ kind: Kind = .legacy, configure: (inout State) -> Void = { _ in }) async throws {
        self.kind = kind
        var initial = State()
        configure(&initial)
        state = Mutex(initial)
        udp = try NWListener(using: .udp)
        udp.newConnectionHandler = { [weak self] in self?.serveDiscovery($0) }
        try await Self.start(udp, queue)
        try await listen(on: .any)
    }

    var panelAddress: HostPort { HostPort(host: "127.0.0.1", port: port.withLock { $0 }) }
    var discoveryAddress: HostPort { HostPort(host: "127.0.0.1", port: udp.port!.rawValue) }
    var zone: Zone { Zone(name: "House", endpoint: .hostPort(host: "127.0.0.1", port: udp.port!)) }
    var received: [Received] { state.withLock { $0.received } }
    var pointers: [Received] { received.filter { if case .pointer = $0 { true } else { false } } }

    func stop() {
        udp.cancel()
        state.withLock { s in
            s.listener?.cancel()
            s.connections.forEach { $0.forceCancel() }
        }
    }

    func push(_ data: Data) {
        state.withLock { $0.connections.last }?.send(content: data, completion: .idempotent)
    }

    func dropConnections() {
        state.withLock { s in
            s.connections.forEach { $0.forceCancel() }
            s.connections = []
        }
    }

    private static func start(_ listener: NWListener, _ queue: DispatchQueue) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
            let once = Once(c)
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.resume(.success(()))
                case .failed(let error): once.resume(.failure(error))
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    private func listen(on wanted: NWEndpoint.Port) async throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: wanted)
        listener.newConnectionHandler = { [weak self] in self?.servePanel($0) }
        try await Self.start(listener, queue)
        port.withLock { $0 = listener.port!.rawValue }
        state.withLock { $0.listener = listener }
    }

    // MARK: Discovery

    private func serveDiscovery(_ connection: NWConnection) {
        connection.start(queue: queue)
        answer(connection)
    }

    private func answer(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, let data, error == nil else { return connection.cancel() }
            let query = Properties.unpack(data)
            // Ports are reused, so a datagram for another program may arrive here.
            guard query.keys.contains("Digest") else { return self.answer(connection) }
            let (reply, restart) = self.state.withLock { s -> (Bool, Double?) in
                s.queries.append(query)
                if s.silentDiscovery { return (false, nil) }
                if s.dropQueries > 0 {
                    s.dropQueries -= 1
                    return (false, nil)
                }
                guard self.kind != .store, let w = Int(query["ScreenWidth"]!), let h = Int(query["ScreenHeight"]!) else { return (true, nil) }
                s.name = query["Name"]!
                let sameDigest = self.kind == .legacy || s.digest == query["Digest"]!
                s.digest = query["Digest"]!
                guard (w, h) != (s.width, s.height) || !sameDigest else { return (true, nil) }
                (s.width, s.height) = (w, h)
                return (true, s.restartDelay)
            }
            if let restart {
                self.dropConnections()
                if restart > 0 {
                    let old = NWEndpoint.Port(rawValue: self.panelAddress.port)!
                    self.state.withLock { $0.listener }?.cancel()
                    Task {
                        try? await Task.sleep(for: .seconds(restart))
                        try? await self.listen(on: old)
                    }
                }
            }
            if reply {
                let address = self.panelAddress
                let (domain, refuses) = self.state.withLock { ($0.domain, $0.refusesOthers && $0.domain != query["Domain"]) }
                let panel = [("Server", address.host), ("Port", "\(address.port)"), ("ConnectDelay", "0")]
                connection.send(content: Properties.pack((refuses ? [] : panel) + (domain.map { [("Domain", $0)] } ?? [])),
                                completion: .idempotent)
            }
            self.answer(connection)
        }
    }

    // MARK: Panel

    private func servePanel(_ connection: NWConnection) {
        connection.start(queue: queue)
        state.withLock {
            $0.connections.append(connection)
            $0.connectionCount += 1
        }
        Task { try? await serve(connection) }
    }

    private func serve(_ c: NWConnection) async throws {
        @Sendable func read(_ n: Int) async throws -> ByteBuffer {
            guard n > 0 else { return ByteBuffer() }
            return try await withCheckedThrowingContinuation { continuation in
                c.receive(minimumIncompleteLength: n, maximumLength: n) { data, _, _, error in
                    if let data, data.count == n {
                        continuation.resume(returning: ByteBuffer(data))
                    } else {
                        continuation.resume(throwing: error ?? NWError.posix(.ECONNRESET))
                    }
                }
            }
        }
        @Sendable func send(_ data: Data) { c.send(content: data, completion: .idempotent) }

        let (width, height, name) = state.withLock { s in
            (s.width, s.height, kind == .store ? "HomeTouch" : kind == .digest ? s.digest + ":" + s.name : s.name)
        }
        send(Data("RFB 003.008\n".utf8))
        _ = try await read(12)
        send(Data([1, 1]))
        _ = try await read(1)
        send(Data([0, 0, 0, 0]))
        _ = try await read(1)
        send(serverInit(width: width, height: height, name: name))

        var sentFirst = false
        while true {
            var type = try await read(1)
            let message: Received
            switch type.u8() {
            case 2:
                var head = try await read(3)
                head.skip(1)
                let count = Int(head.u16())
                var list = try await read(count * 4)
                message = .encodings((0..<count).map { _ in Int32(bitPattern: list.u32()) })
            case 3:
                var body = try await read(9)
                let incremental = body.u8() != 0
                body.skip(4)
                message = .updateRequest(incremental: incremental, width: Int(body.u16()), height: Int(body.u16()))
                if !sentFirst {
                    sentFirst = true
                    send(state.withLock { $0.firstMessage } ?? solidFrame(width: width, height: height, color: 0x102030))
                }
            case 5:
                var body = try await read(5)
                message = .pointer(down: body.u8() != 0, x: Int(body.u16()), y: Int(body.u16()))
            case 6:
                var head = try await read(7)
                head.skip(3)
                _ = try await read(Int(head.u32()))
                continue
            case 100:
                _ = try await read(1)
                var call: [String: String] = [:]
                func text() async throws -> String {
                    var length = try await read(2)
                    let n = Int(length.u16()) * 2
                    var bytes = try await read(n)
                    return String(data: bytes.data(n), encoding: .utf16BigEndian)!
                }
                while case let key = try await text(), !key.isEmpty { call[key] = try await text() }
                message = .api(call)
            case 101:
                message = .sendFrameData
            case 0xC8:
                var body = try await read(5)
                message = .sound(request: body.u32(), status: body.u8())
            case let other:
                message = .unknown(other)
            }
            state.withLock { $0.received.append(message) }
        }
    }
}

// MARK: Messages

/// `sizeFields` as the legacy server sends them: 24 bits per pixel, depth 32.
func serverInit(width: Int, height: Int, name: String, sizeFields: [UInt8] = [24, 32]) -> Data {
    var out = Data()
    out.put(UInt16(width))
    out.put(UInt16(height))
    out.append(contentsOf: sizeFields + [0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0])
    out.put(UInt32(name.utf8.count))
    out.append(Data(name.utf8))
    return out
}

func pixel(_ color: UInt32) -> Data { withUnsafeBytes(of: color.littleEndian) { Data($0) } }

func frame(_ rectangles: [(x: Int, y: Int, width: Int, height: Int, encoding: Int32, body: Data)]) -> Data {
    var out = Data([0, 0])
    out.put(UInt16(rectangles.count))
    for r in rectangles {
        for v in [r.x, r.y, r.width, r.height] { out.put(UInt16(v)) }
        out.put(r.encoding)
        out.append(r.body)
    }
    return out
}

/// One Hextile rectangle in one colour (0xRRGGBB).
func solidFrame(x: Int = 0, y: Int = 0, width: Int, height: Int, color: UInt32) -> Data {
    let tiles = ((width + 15) / 16) * ((height + 15) / 16)
    var body = Data([2]) + pixel(color)
    body.append(Data(count: tiles - 1))     // flags 0: the same background again
    return frame([(x, y, width, height, 5, body)])
}

func cachedFrameMessage(_ data: Data, included: Bool, hash: UInt32? = nil) -> Data {
    var out = Data([101, included ? 1 : 0])
    out.put(UInt32(data.count))
    out.put(hash ?? xxHash32(data))
    return included ? out + data : out
}

func soundMessage(_ request: UInt32, _ mp3: Data, count: Int? = nil) -> Data {
    var out = Data([0xC8])
    out.put(request)
    out.put(UInt32(count ?? mp3.count))
    return out + mp3
}

func apiMessage(_ pairs: [(String, String)]) -> Data {
    var out = Data([100, 0])
    for (name, value) in pairs {
        for text in [name, value] {
            out.put(UInt16(text.utf16.count))
            text.utf16.forEach { out.put($0) }
        }
    }
    out.put(UInt16(0))
    return out
}

// MARK: Helpers

struct NoZones: ZoneDirectory {
    func zones() -> AsyncStream<[Zone]> { AsyncStream { _ in } }
}

struct FixedZones: ZoneDirectory {
    /// Delivered one after the other, as separate network answers are.
    var batches: [[Zone]]
    func zones() -> AsyncStream<[Zone]> {
        let batches = batches
        return AsyncStream { out in
            let task = Task {
                for batch in batches {
                    out.yield(batch)
                    try await Task.sleep(for: .milliseconds(40))
                }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }
}

final class TestMemory: ZoneMemory {
    let saved: Mutex<[String: SavedZone]>
    init(_ saved: SavedZone? = nil) { self.saved = Mutex(saved.map { ["House": $0] } ?? [:]) }
    var house: SavedZone? { load("House") }
    func load(_ zone: String) -> SavedZone? { saved.withLock { $0[zone] } }
    func save(_ value: SavedZone, for zone: String) { saved.withLock { $0[zone] = value } }
}

final class Log: Sendable {
    private let list = Mutex<[PanelEvent]>([])
    var events: [PanelEvent] { list.withLock { $0 } }
    func add(_ event: PanelEvent) { list.withLock { $0.append(event) } }
}

/// Runs a client and records what it reports.
final class Run: Sendable {
    let client: PanelClient
    private let log = Log()
    private let task = Mutex<Task<Void, Never>?>(nil)

    init(zones: any ZoneDirectory, memory: TestMemory = TestMemory(),
         cache: FrameCache? = nil, sound: (any SoundOutput)? = nil, panel: PanelDescription = .test(),
         timing: PanelClient.Timing = .test) {
        client = PanelClient(panel: panel, zones: zones, memory: memory, cache: cache, sound: sound, timing: timing)
        let running = Task { [client, log] in
            await client.run("House") { log.add($0) }
        }
        task.withLock { $0 = running }
    }

    deinit { task.withLock { $0?.cancel() } }

    var images: [CGImage] {
        log.events.compactMap { if case .image(let image, _) = $0 { image } else { nil } }
    }
    var sizes: [CGSize] {
        log.events.compactMap { if case .connected(let size) = $0 { size } else { nil } }
    }
    var calls: [[String: String]] {
        log.events.compactMap { if case .api(let call) = $0 { call } else { nil } }
    }
    var screens: [PanelScreen?] {
        log.events.compactMap { if case .screen(let screen) = $0 { .some(screen) } else { nil } }
    }
    /// The answers to actions: nil for done.
    var answers: [(request: Int, refusal: String?)] {
        log.events.compactMap { if case .actionResult(let n, let refusal) = $0 { (n, refusal) } else { nil } }
    }
    var problems: [String] {
        log.events.compactMap { if case .connecting(let p?) = $0 { p } else { nil } }
    }

    func stop() async {
        let running = task.withLock { $0 }
        running?.cancel()
        await running?.value
    }
}

extension PanelDescription {
    func served(as name: String) -> ServedPanel { ServedPanel(name: Data(name.utf8), width: width, height: height) }

    static func test(_ width: Int = 64, _ height: Int = 48, name: String = "Test") -> PanelDescription {
        PanelDescription(name: name, width: width, height: height, formFactor: "iPhone", device: "iPhone")
    }
}

extension PanelClient.Timing {
    static let test = PanelClient.Timing(locate: .seconds(2), connect: .seconds(2), headStart: .milliseconds(200), startup: .seconds(2),
                                         settle: .milliseconds(150), retry: [.milliseconds(50)])
}

/// Waits until `condition` holds. False when it does not within the limit.
func eventually(_ limit: Double = 5, _ condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + .seconds(limit)
    while ContinuousClock.now < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

/// The colour (0xRRGGBB) of one pixel of a picture.
func color(_ image: CGImage, _ x: Int, _ y: Int) -> UInt32 {
    let data = image.dataProvider!.data! as Data
    let i = y * image.bytesPerRow + x * 4
    return UInt32(data[i]) << 16 | UInt32(data[i + 1]) << 8 | UInt32(data[i + 2])
}

func temporaryFolder() -> URL { FileManager.default.temporaryDirectory.appending(path: "PanelEngineTests-\(UUID().uuidString)") }
