import CoreGraphics
import Foundation
import Network
import Synchronization

public enum PanelEvent: Sendable {
    /// Looking for the server, or trying again after a failure.
    case connecting(lastProblem: String?)
    case connected(size: CGSize)
    case image(CGImage, changed: CGRect)
    case api([String: String])
    /// What is on the screen from now on, or nil when that is not known. A new connection starts without it.
    case screen(PanelScreen?)
    /// The answer to an action. `refusal` is nil when it was done.
    case actionResult(request: Int, refusal: String?)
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
    /// The server said that it is for tests. Nil until it was heard, also in what older versions saved.
    public var isTest: Bool?

    public init(manager: HostPort? = nil, panel: HostPort? = nil,
                query: Data? = nil, served: ServedPanel? = nil,
                latitude: Double? = nil, longitude: Double? = nil, isTest: Bool? = nil) {
        self.manager = manager
        self.panel = panel
        self.query = query
        self.served = served
        self.latitude = latitude
        self.longitude = longitude
        self.isTest = isTest
    }

    /// Takes over what the server announces. A location that it does not say now stays as it was.
    public mutating func learn(_ zone: Zone) {
        latitude = zone.latitude ?? latitude
        longitude = zone.longitude ?? longitude
        isTest = zone.isTest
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
        /// How long a server may be silent in the middle of a message, or before its first picture.
        /// Long, because a slow server that is left starts its work again.
        var stall = Duration.seconds(30)
        var retry: [Duration] = [.milliseconds(250), .seconds(1), .seconds(2), .seconds(5)]
    }

    private var panel: PanelDescription
    private let zones: any ZoneDirectory
    private let memory: any ZoneMemory
    private let cache: FrameCache?
    private let sound: (any SoundOutput)?
    private let timing: Timing

    /// The session in use and the size it was made for.
    private let active = Mutex<(session: PanelSession, panel: PanelDescription)?>(nil)
    private var settling: Task<Void, any Error>?

    /// Without `sound`, servers are told that this device cannot play any.
    public init(panel: PanelDescription, zones: any ZoneDirectory, memory: any ZoneMemory, cache: FrameCache?,
                sound: (any SoundOutput)?) {
        self.init(panel: panel, zones: zones, memory: memory, cache: cache, sound: sound, timing: Timing())
    }

    init(panel: PanelDescription, zones: any ZoneDirectory, memory: any ZoneMemory, cache: FrameCache?,
         sound: (any SoundOutput)?, timing: Timing) {
        self.panel = panel
        self.panel.canPlaySound = sound != nil
        self.sound = sound
        self.zones = zones
        self.memory = memory
        self.cache = cache
        self.timing = timing
    }

    /// Stays connected to this device's panel in a zone, named as its server announces it, until the calling
    /// task is cancelled. One call at a time.
    public func run(_ zone: String, onEvent: @escaping @Sendable (PanelEvent) async -> Void) async {
        var failures = 0
        var problem: String?
        while !Task.isCancelled {
            let used = panel
            await onEvent(.connecting(lastProblem: problem))
            do {
                // A saved port whose session failed gets no second chance before the server is asked.
                let session = try await connect(zone, as: used, trySavedPort: failures == 0)
                active.withLock { $0 = (session, used) }
                defer { active.withLock { $0 = nil } }
                if used.sameSize(as: panel) {
                    await onEvent(.connected(size: CGSize(width: session.width, height: session.height)))
                    let start = ContinuousClock.now
                    // A sound belongs to its connection.
                    defer { sound?.stop() }
                    do {
                        try await session.run(playsSound: sound != nil, stall: timing.stall) { [sound] event in
                            switch event {
                            case .image(let image, let changed): await onEvent(.image(image, changed: changed))
                            case .api(let call): await onEvent(.api(call))
                            case .screen(let screen): await onEvent(.screen(screen))
                            case .actionResult(let request, let refusal):
                                await onEvent(.actionResult(request: request, refusal: refusal))
                            case .play(let request, let mp3): sound?.play(mp3) { session.report($0, for: request) }
                            case .stopSound: sound?.stop()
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
        self.panel.canPlaySound = sound != nil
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

    /// Does something with an item of the screen's list. Returns the number that the answer will have,
    /// or nil when there is no server that knows lists.
    @discardableResult
    public nonisolated func act(_ action: PanelAction, on item: String) -> Int? {
        active.withLock { $0?.session }?.act(action, on: item)
    }

    /// Someone is reading the screen's list. Without this the server closes a window that is not touched for a while.
    public nonisolated func reportReading() {
        active.withLock { $0?.session }?.reportReading()
    }

    // MARK: Connecting

    private func connect(_ name: String, as panel: PanelDescription, trySavedPort: Bool) async throws -> PanelSession {
        let saved = memory.load(name)
        let query = panel.query(for: name)
        // After another query the server could answer differently, so the saved port is only good for the same one.
        if trySavedPort, let saved, let address = saved.panel, let served = saved.served,
           served.identifiesPanel, saved.query == query {
            return try await connect(savedPort: address, expecting: served, zone: name, saved, query)
        }
        do {
            return try await ask(name, saved, query)
        } catch ClientError.zoneNotFound {
            // Nobody answered, as when the server restarted with another discovery port. An old size is
            // better than no panel, so only the name must still be this device's.
            guard let saved, let address = saved.panel, let served = saved.served, served.identifiesPanel,
                  let old = saved.query, Properties.unpack(old)["Name"] == panel.name else { throw ClientError.zoneNotFound(name) }
            return try await open(address, expecting: served)
        }
    }

    /// Tries the port used last time, and asks the server where the panel is as soon as that fails or takes long.
    private func connect(savedPort address: HostPort, expecting served: ServedPanel, zone name: String,
                         _ saved: SavedZone, _ query: Data) async throws -> PanelSession {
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
                        do { return .success(try await self.ask(name, saved, query)) } catch { return .failure(error) }
                    }
                }
            }
            throw problem
        }
    }

    /// Asks the server for the panel's port, connects, and remembers both and what the server then said.
    private func ask(_ name: String, _ saved: SavedZone?, _ query: Data) async throws -> PanelSession {
        guard let reply = await locate(name, saved?.manager, query) else { throw ClientError.zoneNotFound(name) }
        let session = try await open(reply.panel, expecting: nil)
        // The app may have learned more since `saved` was read.
        var known = memory.load(name) ?? saved ?? SavedZone()
        known.manager = reply.manager ?? known.manager
        known.panel = reply.panel
        known.query = query
        known.served = session.served
        if let zone = reply.zone { known.learn(zone) }
        memory.save(known, for: name)
        return session
    }

    /// Asks the server at its remembered address, which also works where Bonjour does not, as over Tailscale.
    /// Looks for it with Bonjour if there is no such address, no quick answer, or if another house answers.
    private func locate(_ name: String, _ remembered: HostPort?, _ query: Data) async -> DiscoveryReply? {
        enum Step: Sendable { case remembered(DiscoveryReply?), announced(DiscoveryReply?), noAnswerYet, unnamedWillDo, timeIsUp }
        let (zones, limit, headStart) = (zones, timing.locate, timing.headStart)
        return await withTaskGroup(of: Step.self) { group in
            defer { group.cancelAll() }
            var isLooking = false
            var unnamed: DiscoveryReply?
            func look() {
                guard !isLooking else { return }
                isLooking = true
                group.addTask { .announced(await Self.findAndAsk(name, zones, query, limit)) }
                group.addTask {
                    try? await Task.sleep(for: limit)
                    return .timeIsUp
                }
            }
            if let remembered, let port = NWEndpoint.Port(rawValue: remembered.port) {
                // Another house may have this address by now. A new server that sees it is not meant
                // makes no panel. The query's end mark (two bytes) moves behind the added field.
                let query = query.dropLast(2) + Properties.pack([("Domain", name)])
                group.addTask {
                    .remembered(await Discovery.ask(.hostPort(host: .init(remembered.host), port: port), query: query, timeout: limit))
                }
                group.addTask {
                    try? await Task.sleep(for: headStart)
                    return .noAnswerYet
                }
            } else {
                look()
            }
            for await step in group {
                switch step {
                case .remembered(let reply?) where reply.domain == name:
                    return reply
                case .remembered(let reply?) where reply.domain == nil:
                    // Two houses may use the same private address, and this server does not say which one it is.
                    // So a server that announces the right name is preferred, if it answers soon.
                    unnamed = reply
                    look()
                    group.addTask {
                        try? await Task.sleep(for: .milliseconds(300))
                        return .unnamedWillDo
                    }
                case .remembered, .noAnswerYet:
                    look()
                case .announced(let reply?):
                    return reply
                case .announced(nil), .unnamedWillDo:
                    if let unnamed { return unnamed }
                case .timeIsUp:
                    return unnamed
                }
            }
            return nil
        }
    }

    /// Finds the server by the name it announces, and asks it.
    private static func findAndAsk(_ name: String, _ zones: any ZoneDirectory, _ query: Data, _ limit: Duration) async -> DiscoveryReply? {
        guard let zone = await zones.find(name) else { return nil }
        // The legacy server answers on IPv4 only, so that goes first.
        var reply = await first([
            { @Sendable in await Discovery.ask(zone.endpoint, query: query, ipv4Only: true, timeout: limit) },
            { @Sendable in
                try? await Task.sleep(for: .seconds(1))
                return await Discovery.ask(zone.endpoint, query: query, timeout: limit)
            },
        ])
        reply?.zone = zone
        return reply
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
