import CoreGraphics
import Foundation
import Network
import Synchronization

public enum PanelTarget: Sendable, Equatable {
    /// A HomeTouch server by the name it announces.
    case zone(String)
    /// A panel port entered by hand.
    case direct(HostPort)
}

public enum PanelEvent: Sendable {
    /// Looking for the server, or trying again after a failure.
    case connecting(lastProblem: String?)
    case connected(size: CGSize)
    case image(CGImage, changed: CGRect)
    case api([String: String])
}

/// What is remembered about a zone, so that it can be reached where Bonjour cannot, as over Tailscale.
public struct SavedZone: Sendable, Equatable, Codable {
    /// The server's address and discovery port.
    public var manager: HostPort?
    /// Where the panel was last served.
    public var panel: HostPort?
    /// The discovery query that led there, and what the server then said about the panel.
    public var query: Data?
    public var served: ServedPanel?
    /// Where the house is, as the server announces it.
    public var latitude: Double?
    public var longitude: Double?

    public init(manager: HostPort? = nil, panel: HostPort? = nil,
                query: Data? = nil, served: ServedPanel? = nil,
                latitude: Double? = nil, longitude: Double? = nil) {
        self.manager = manager
        self.panel = panel
        self.query = query
        self.served = served
        self.latitude = latitude
        self.longitude = longitude
    }
}

public protocol ZoneMemory: Sendable {
    func load(_ zone: String) -> SavedZone?
    func save(_ saved: SavedZone, for zone: String)
}

enum ClientError: Error { case zoneNotFound(String) }

/// Keeps this device connected to its panel: finds the server, reconnects, and follows size changes.
public actor PanelClient {
    struct Timing: Sendable {
        /// How long to look for the server before trying the remembered panel port.
        var locate = Duration.seconds(4)
        var connect = Duration.seconds(8)
        /// How long the saved port is tried alone, before the server is asked as well.
        var headStart = Duration.seconds(1)
        /// How long a port may refuse: a server that has just been started is not listening yet.
        var startup = Duration.seconds(3)
        /// How long the size must stay the same before it is used. Folding changes it several times.
        var settle = Duration.milliseconds(250)
        var retry: [Duration] = [.milliseconds(250), .seconds(1), .seconds(2), .seconds(5)]
    }

    private var panel: PanelDescription
    private let zones: any ZoneDirectory
    private let memory: any ZoneMemory
    private let cache: FrameCache?
    private let timing: Timing

    /// The session in use and the size it was made for.
    private let active = Mutex<(session: PanelSession, panel: PanelDescription)?>(nil)
    private var settling: Task<Void, any Error>?

    public init(panel: PanelDescription, zones: any ZoneDirectory, memory: any ZoneMemory, cache: FrameCache?) {
        self.init(panel: panel, zones: zones, memory: memory, cache: cache, timing: Timing())
    }

    init(panel: PanelDescription, zones: any ZoneDirectory, memory: any ZoneMemory, cache: FrameCache?, timing: Timing) {
        self.panel = panel
        self.zones = zones
        self.memory = memory
        self.cache = cache
        self.timing = timing
    }

    /// Stays connected until the calling task is cancelled. One call at a time.
    public func run(_ target: PanelTarget, onEvent: @escaping @Sendable (PanelEvent) async -> Void) async {
        var failures = 0
        var problem: String?
        while !Task.isCancelled {
            let used = panel
            await onEvent(.connecting(lastProblem: problem))
            do {
                // A saved port whose session failed gets no second chance before the server is asked.
                let session = try await connect(target, as: used, trySavedPort: failures == 0)
                active.withLock { $0 = (session, used) }
                defer { active.withLock { $0 = nil } }
                if used.sameSize(as: panel) {
                    await onEvent(.connected(size: CGSize(width: session.width, height: session.height)))
                    let start = ContinuousClock.now
                    do {
                        try await session.run { event in
                            switch event {
                            case .image(let image, let changed): await onEvent(.image(image, changed: changed))
                            case .api(let call): await onEvent(.api(call))
                            }
                        }
                    } catch {
                        // A session that worked for a while says nothing about the next one.
                        if ContinuousClock.now - start > .seconds(10) { failures = 0 }
                        throw error
                    }
                } else {
                    session.close()
                }
            } catch {
                problem = "\(error)"
            }
            // Another size is the reason, not a failure: connect again at once.
            guard used.sameSize(as: panel) else {
                problem = nil
                continue
            }
            try? await Task.sleep(for: timing.retry[min(failures, timing.retry.count - 1)])
            failures += 1
        }
    }

    /// This device's current size and safe area. Another size reconnects once it settles.
    public func update(_ panel: PanelDescription) {
        self.panel = panel
        settling?.cancel()
        settling = Task { [weak self, timing] in
            try await Task.sleep(for: timing.settle)
            await self?.applySize()
        }
    }

    /// The one place that tells the server about another size. A resize message on the open
    /// connection, if the Store gets one, belongs here.
    private func applySize() {
        guard let current = active.withLock({ $0 }), !current.panel.sameSize(as: panel) else { return }
        current.session.close()
    }

    /// Reports a finger. Call it from one thread, so that press and release stay in order.
    public nonisolated func pointer(down: Bool, x: Int, y: Int) {
        active.withLock { $0?.session }?.pointer(down: down, x: x, y: y)
    }

    // MARK: Connecting

    private func connect(_ target: PanelTarget, as panel: PanelDescription, trySavedPort: Bool) async throws -> PanelSession {
        switch target {
        case .direct(let address):
            return try await open(address, expecting: nil)
        case .zone(let name):
            let saved = memory.load(name)
            // After another query the server could answer differently, so the saved port is only good for the same one.
            if trySavedPort, let saved, let address = saved.panel, let served = saved.served,
               served.identifiesPanel, saved.query == panel.query {
                return try await connect(savedPort: address, expecting: served, zone: name, saved, as: panel)
            }
            do {
                return try await ask(name, saved, as: panel)
            } catch ClientError.zoneNotFound {
                // Nobody answered, as when the server restarted with another discovery port. An old size is
                // better than no panel, so only the name must still be this device's.
                guard let saved, let address = saved.panel, let served = saved.served, let query = saved.query,
                      Properties.unpack(query)["Name"] == panel.name else { throw ClientError.zoneNotFound(name) }
                return try await open(address, expecting: served)
            }
        }
    }

    /// Tries the port used last time, and asks the server where the panel is as soon as that fails or takes long.
    private func connect(savedPort address: HostPort, expecting served: ServedPanel, zone name: String,
                         _ saved: SavedZone, as panel: PanelDescription) async throws -> PanelSession {
        let (cache, timing) = (cache, timing)
        return try await withThrowingTaskGroup(of: Result<PanelSession, any Error>?.self) { group in
            group.addTask {
                let session = try? await PanelSession.open(address, expecting: served, cache: cache, timeout: timing.connect)
                return session.map { .success($0) }
            }
            group.addTask {
                try? await Task.sleep(for: timing.headStart)
                return nil
            }
            var asked = false
            var problem: any Error = ClientError.zoneNotFound(name)
            while let result = try await group.next() {
                switch result {
                case .success(let session):
                    group.cancelAll()
                    for try await late in group { try? late?.get().close() }
                    return session
                case .failure(let error):
                    problem = error
                case nil:
                    guard !asked else { continue }
                    asked = true
                    group.addTask {
                        do { return .success(try await self.ask(name, saved, as: panel)) } catch { return .failure(error) }
                    }
                }
            }
            throw problem
        }
    }

    /// Asks the server for the panel's port, connects, and remembers both and what the server then said.
    private func ask(_ name: String, _ saved: SavedZone?, as panel: PanelDescription) async throws -> PanelSession {
        guard let reply = await locate(name, saved?.manager, panel) else { throw ClientError.zoneNotFound(name) }
        let session = try await open(reply.panel, expecting: nil)
        memory.save(SavedZone(manager: reply.manager ?? saved?.manager, panel: reply.panel,
                              query: panel.query, served: session.served,
                              latitude: reply.zone?.latitude ?? saved?.latitude,
                              longitude: reply.zone?.longitude ?? saved?.longitude), for: name)
        return session
    }

    /// Asks the announced server and the remembered address. The first answer wins.
    private func locate(_ name: String, _ remembered: HostPort?, _ panel: PanelDescription) async -> DiscoveryReply? {
        let (zones, limit) = (zones, timing.locate)
        let end = ContinuousClock.now + limit
        return await withTaskGroup(of: DiscoveryReply?.self) { group in
            group.addTask {
                guard let zone = await zones.find(name) else { return nil }
                // The legacy server answers on IPv4 only, so that goes first.
                var reply = await first([
                    { @Sendable in await Discovery.ask(zone.endpoint, for: panel, ipv4Only: true, timeout: limit) },
                    { @Sendable in
                        try? await Task.sleep(for: .seconds(1))
                        return await Discovery.ask(zone.endpoint, for: panel, timeout: limit)
                    },
                ])
                reply?.zone = zone
                return reply
            }
            if let remembered, let port = NWEndpoint.Port(rawValue: remembered.port) {
                group.addTask {
                    // A server found by name is certainly the right one, so it gets a short head start.
                    try? await Task.sleep(for: .milliseconds(300))
                    return await Discovery.ask(.hostPort(host: .init(remembered.host), port: port), for: panel, timeout: limit)
                }
            }
            group.addTask {
                try? await Task.sleep(until: end, clock: .continuous)
                return nil
            }
            // The last task is the time limit; the others may end early without an answer.
            for await reply in group {
                if reply != nil || ContinuousClock.now >= end {
                    group.cancelAll()
                    return reply
                }
            }
            return nil
        }
    }

    private func open(_ address: HostPort, expecting served: ServedPanel?) async throws -> PanelSession {
        let end = ContinuousClock.now + timing.startup
        while true {
            do {
                return try await PanelSession.open(address, expecting: served, cache: cache, timeout: timing.connect)
            } catch ConnectionError.refused where ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}

/// The first result that is not nil. The rest are cancelled.
private func first<T: Sendable>(_ attempts: [@Sendable () async -> T?]) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        for attempt in attempts { group.addTask(operation: attempt) }
        for await result in group {
            if let result {
                group.cancelAll()
                return result
            }
        }
        return nil
    }
}
