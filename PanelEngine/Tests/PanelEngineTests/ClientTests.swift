import CoreGraphics
import Foundation
import Network
import Testing
@testable import PanelEngine

/// The client against a fake server. Tests that hold for any server run against both kinds.
@Suite(.timeLimit(.minutes(1))) struct ClientTests {
    @Test(arguments: [FakeServer.Kind.legacy, .store]) func connectsAndShowsThePicture(_ kind: FakeServer.Kind) async throws {
        let server = try await FakeServer(kind)
        defer { server.stop() }
        let memory = TestMemory()
        let start = ContinuousClock.now
        let run = Run(zones: FixedZones(batches: [[server.zone]]), memory: memory)
        #expect(await eventually { !run.images.isEmpty })
        #expect(ContinuousClock.now - start < .seconds(1), "no waiting beyond the network itself")
        #expect(color(run.images[0], 63, 47) == 0x102030)
        #expect(run.sizes == [CGSize(width: 64, height: 48)])
        #expect(await eventually { server.received.count >= 3 })
        #expect(server.received == [.encodings([5, 0, 102]), .updateRequest(incremental: false, width: 64, height: 48),
                                    .updateRequest(incremental: true, width: 64, height: 48)])
        #expect(memory.house == SavedZone(manager: server.discoveryAddress, panel: server.panelAddress,
                                          query: PanelDescription.test().query(for: "House"),
                                          served: PanelDescription.test().served(as: kind == .store ? "HomeTouch" : "Test"),
                                          isTest: false))
    }

    @Test func aLostQueryIsSentAgain() async throws {
        let server = try await FakeServer { $0.dropQueries = 2 }
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]))
        #expect(await eventually { !run.images.isEmpty })
        #expect(run.problems.isEmpty, "within one attempt")
    }

    /// A computer on both Ethernet and Wi-Fi may answer from its other address.
    @Test(.enabled(if: TwoAddressServer.otherAddress != nil), arguments: [false, true])
    func anAnswerMayComeFromAnotherAddressOfTheServer(anotherPort: Bool) async throws {
        let answer = Properties.pack([("Server", "10.0.0.7"), ("Port", "6402")])
        let server = try TwoAddressServer(answer: answer, anotherPort: anotherPort)
        defer { server.stop() }
        let endpoint = NWEndpoint.hostPort(host: .init(server.address.host), port: .init(rawValue: server.address.port)!)
        let reply = await Discovery.ask(endpoint, query: Data([0, 0]), timeout: .seconds(1))
        #expect(reply?.panel == (anotherPort ? nil : HostPort(host: "10.0.0.7", port: 6402)))
        #expect(reply?.manager == (anotherPort ? nil : server.address), "the address that is known to listen")
    }

    @Test func findsItsZoneAmongOthersInLaterBatches() async throws {
        let wrong = try await FakeServer(), right = try await FakeServer()
        defer { wrong.stop(); right.stop() }
        var other = wrong.zone
        other.name = "Other house"
        let run = Run(zones: FixedZones(batches: [[], [other], [other, right.zone]]))
        #expect(await eventually { !run.images.isEmpty })
        #expect(wrong.state.withLock { $0.queries.isEmpty })
    }

    @Test func waitsForAServerThatIsNotListeningYet() async throws {
        let server = try await FakeServer { $0.restartDelay = 0.5 }
        defer { server.stop() }
        // Another size than the server has: it restarts, and its port refuses for half a second.
        let run = Run(zones: FixedZones(batches: [[server.zone]]), panel: .test(100, 80))
        #expect(await eventually { !run.images.isEmpty })
        #expect(run.problems.isEmpty)
    }

    // MARK: Away from home

    @Test(arguments: [FakeServer.Kind.legacy, .store]) func reachesTheRememberedAddressWithoutBonjour(_ kind: FakeServer.Kind) async throws {
        let server = try await FakeServer(kind)
        defer { server.stop() }
        let run = Run(zones: NoZones(), memory: TestMemory(SavedZone(manager: server.discoveryAddress)))
        #expect(await eventually { !run.images.isEmpty })
    }

    enum Remembered: CaseIterable { case sameHouse, anotherHouse, refusingHouse, unnamedHouse, silent }

    /// A house answers at the remembered address, and one with the right name is announced.
    @Test(arguments: Remembered.allCases) func theRememberedAddressGoesFirstUnlessItIsAnotherHouse(_ kind: Remembered) async throws {
        let remembered = try await FakeServer {
            $0.domain = switch kind {
            case .sameHouse: "House"
            case .anotherHouse, .refusingHouse: "Other house"
            case .unnamedHouse, .silent: nil
            }
            $0.silentDiscovery = kind == .silent
            $0.refusesOthers = kind == .refusingHouse
        }
        let announced = try await FakeServer()
        defer { remembered.stop(); announced.stop() }
        var timing = PanelClient.Timing.test
        // Another house must lead to Bonjour at once, not after the wait for an answer.
        timing.headStart = kind == .silent ? .milliseconds(200) : .seconds(30)
        timing.locate = .seconds(30)
        let run = Run(zones: FixedZones(batches: [[announced.zone]]),
                      memory: TestMemory(SavedZone(manager: remembered.discoveryAddress)), timing: timing)
        #expect(await eventually { !run.images.isEmpty })
        #expect(run.problems.isEmpty)
        #expect(remembered.state.withLock { $0.queries.first?["Domain"] } == "House")
        #expect(announced.state.withLock { $0.queries.allSatisfy { $0["Domain"] == nil } })
        #expect(remembered.state.withLock { $0.connectionCount } == (kind == .sameHouse ? 1 : 0))
        #expect(announced.state.withLock { $0.queries.isEmpty } == (kind == .sameHouse))
    }

    /// The device has another size than last time, so it asks, and nobody answers.
    @Test(arguments: [FakeServer.Kind.legacy, .digest]) func fallsBackToTheRememberedPort(_ kind: FakeServer.Kind) async throws {
        let server = try await FakeServer(kind) { $0.silentDiscovery = true }
        defer { server.stop() }
        let run = Run(zones: NoZones(), memory: TestMemory(saved(server)), panel: .test(100, 80))
        #expect(await eventually { !run.images.isEmpty })
        #expect(server.state.withLock { !$0.queries.isEmpty })
    }

    /// Such a port may belong to any panel by now, also in another house with the same addresses.
    @Test func aRememberedPortThatNamesNoPanelIsNotUsedUnasked() async throws {
        let server = try await FakeServer(.store) { $0.silentDiscovery = true }
        defer { server.stop() }
        let run = Run(zones: NoZones(), memory: TestMemory(saved(server)))
        #expect(await eventually { !run.problems.isEmpty })
        #expect(server.state.withLock { $0.connectionCount } == 0)
    }

    @Test func refusesAnotherPanelOnTheRememberedPort() async throws {
        let server = try await FakeServer { $0.silentDiscovery = true; $0.name = "Kitchen" }
        defer { server.stop() }
        let run = Run(zones: NoZones(), memory: TestMemory(saved(server)), panel: .test(100, 80))
        #expect(await eventually { !run.problems.isEmpty })
        #expect(run.problems.first == "wrongPanel")
        #expect(run.images.isEmpty && server.received.isEmpty)
    }

    @Test func aRememberedPortOfAnotherPanelNameIsNotUsed() async throws {
        let server = try await FakeServer(.digest) { $0.silentDiscovery = true }
        defer { server.stop() }
        let run = Run(zones: NoZones(), memory: TestMemory(saved(server)), panel: .test(name: "New name"))
        #expect(await eventually { !run.problems.isEmpty })
        #expect(server.state.withLock { $0.connectionCount } == 0)
    }

    // MARK: The saved port first

    @Test(arguments: [FakeServer.Kind.legacy, .digest]) func theSecondTimeNobodyIsAsked(_ kind: FakeServer.Kind) async throws {
        let server = try await FakeServer(kind)
        defer { server.stop() }
        // Not ASCII: the name is compared as it came.
        let panel = PanelDescription.test(name: "סלון")
        let memory = TestMemory()
        let first = Run(zones: FixedZones(batches: [[server.zone]]), memory: memory, panel: panel)
        #expect(await eventually { !first.images.isEmpty })
        await first.stop()
        let queries = server.state.withLock { $0.queries.count }

        let second = Run(zones: FixedZones(batches: [[server.zone]]), memory: memory, panel: panel)
        #expect(await eventually { !second.images.isEmpty })
        #expect(server.state.withLock { $0.queries.count } == queries)
    }

    @Test func aServerThatNamesNoPanelIsAskedEveryTime() async throws {
        let server = try await FakeServer(.store)
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]), memory: TestMemory(saved(server)))
        #expect(await eventually { !run.images.isEmpty })
        #expect(server.state.withLock { !$0.queries.isEmpty && $0.connectionCount == 1 })
    }

    enum Change: CaseIterable { case name, size, digestOnly }

    @Test(arguments: Change.allCases) func somethingElseOnTheSavedPortIsLeftAndTheServerAsked(_ change: Change) async throws {
        let server = try await FakeServer(change == .digestOnly ? .digest : .legacy)
        defer { server.stop() }
        let memory = TestMemory(saved(server))
        server.state.withLock { s in
            switch change {
            case .name: s.name = "Kitchen"
            case .size: s.width = 100
            case .digestOnly: s.digest = "0123456789ab"
            }
        }
        // Only the comparison may lead to the query, not a slow connection.
        var timing = PanelClient.Timing.test
        timing.headStart = .seconds(30)
        let run = Run(zones: FixedZones(batches: [[server.zone]]), memory: memory, timing: timing)
        #expect(await eventually { !run.images.isEmpty })
        #expect(run.problems.isEmpty)
        #expect(run.sizes == [CGSize(width: 64, height: 48)])
        #expect(server.state.withLock { !$0.queries.isEmpty && $0.connectionCount == 2 })
        let greetings = server.received.filter { if case .encodings = $0 { true } else { false } }
        #expect(greetings.count == 1, "nothing is sent to the other panel")
    }

    @Test func aChangeOfThisDeviceIsReportedBeforeConnecting() async throws {
        let server = try await FakeServer(.digest)
        defer { server.stop() }
        var panel = PanelDescription.test()
        panel.safeLeft = 20
        let run = Run(zones: FixedZones(batches: [[server.zone]]), memory: TestMemory(saved(server)), panel: panel)
        #expect(await eventually { !run.images.isEmpty })
        #expect(server.state.withLock { $0.queries.first?["SafeLeft"] == "20" && $0.connectionCount == 1 })
    }

    @Test func aRefusedSavedPortAsksAtOnce() async throws {
        let old = try await FakeServer(), server = try await FakeServer()
        defer { server.stop() }
        var memory = saved(server)
        memory.panel = old.panelAddress
        old.stop()
        try await Task.sleep(for: .milliseconds(50))
        var timing = PanelClient.Timing.test
        timing.headStart = .seconds(30)
        let run = Run(zones: FixedZones(batches: [[server.zone]]), memory: TestMemory(memory), timing: timing)
        #expect(await eventually { !run.images.isEmpty })
        #expect(run.problems.isEmpty)
    }

    @Test func aSilentSavedPortDoesNotHoldUpTheQuery() async throws {
        let silent = try NWListener(using: .tcp)
        silent.newConnectionHandler = { $0.start(queue: .global()) }
        silent.start(queue: .global())
        let server = try await FakeServer()
        defer { silent.cancel(); server.stop() }
        #expect(await eventually { (silent.port?.rawValue ?? 0) != 0 })
        var memory = saved(server)
        memory.panel = HostPort(host: "127.0.0.1", port: silent.port!.rawValue)
        let start = ContinuousClock.now
        let run = Run(zones: FixedZones(batches: [[server.zone]]), memory: TestMemory(memory))
        #expect(await eventually { !run.images.isEmpty })
        #expect(ContinuousClock.now - start < .seconds(1.5), "the silent port has 2 seconds")
    }

    @Test func aSavedPortWhoseSessionFailsIsNotTriedForever() async throws {
        let server = try await FakeServer { $0.firstMessage = Data([77]) }
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]), memory: TestMemory(saved(server)))
        #expect(await eventually { run.problems.count >= 2 })
        #expect(server.state.withLock { !$0.queries.isEmpty })
    }

    /// What this device remembers after it was connected to that server.
    private func saved(_ server: FakeServer) -> SavedZone {
        let panel = PanelDescription.test()
        let query = panel.query(for: "House")
        let digest = Properties.unpack(query)["Digest"]!
        server.state.withLock { $0.digest = digest }
        let name = switch server.kind {
        case .legacy: "Test"
        case .digest: digest + ":Test"
        case .store: "HomeTouch"
        }
        return SavedZone(manager: server.discoveryAddress, panel: server.panelAddress, query: query,
                         served: panel.served(as: name))
    }

    @Test func reportsAndRetriesWhenNothingAnswers() async throws {
        let server = try await FakeServer { $0.silentDiscovery = true }
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]))
        #expect(await eventually { !run.problems.isEmpty })
        server.state.withLock { $0.silentDiscovery = false }
        #expect(await eventually { !run.images.isEmpty })
    }

    // MARK: Size changes

    @Test func aNewSizeReconnectsAtThatSize() async throws {
        let server = try await FakeServer { $0.restartDelay = 0.2 }
        defer { server.stop() }
        var timing = PanelClient.Timing.test
        timing.settle = .milliseconds(500)
        let run = Run(zones: FixedZones(batches: [[server.zone]]), timing: timing)
        #expect(await eventually { !run.images.isEmpty })
        // Folding reports several sizes on the way, for longer than the wait after the last one.
        for width in [70, 80, 90] {
            await run.client.update(.test(width, 60))
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(await eventually { run.images.last?.width == 90 })
        #expect(run.sizes == [CGSize(width: 64, height: 48), CGSize(width: 90, height: 60)])
        let asked = Set(server.state.withLock { $0.queries.compactMap { $0["ScreenWidth"] } })
        #expect(asked == ["64", "90"], "a legacy server restarts for every size it is asked for")
        #expect(run.problems.isEmpty)
    }

    @Test func aNewSizeDoesNotWaitLikeAFailure() async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        var timing = PanelClient.Timing.test
        timing.retry = [.seconds(30)]
        let run = Run(zones: FixedZones(batches: [[server.zone]]), timing: timing)
        #expect(await eventually { !run.images.isEmpty })
        await run.client.update(.test(100, 80))
        #expect(await eventually { run.images.last?.width == 100 })
    }

    @Test func aServerThatKeepsItsSizeIsUsedAsItIs() async throws {
        let server = try await FakeServer(.store)
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]))
        #expect(await eventually { !run.images.isEmpty })
        await run.client.update(.test(90, 60))
        #expect(await eventually { run.sizes.count == 2 })
        try await Task.sleep(for: .milliseconds(400))
        #expect(run.sizes.count == 2, "one reconnection, not an endless series")
        #expect(run.images.last?.width == 64)
    }

    @Test func theSameSizeOrAnotherSafeAreaKeepsTheConnection() async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]))
        #expect(await eventually { !run.images.isEmpty })
        var panel = PanelDescription.test()
        panel.safeTop = 20
        await run.client.update(.test(90, 60))
        await run.client.update(panel)
        try await Task.sleep(for: .milliseconds(300))
        #expect(server.state.withLock { $0.connectionCount } == 1)
    }

    // MARK: Touch

    @Test func pressesAndReleasesArriveInOrder() async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]))
        #expect(await eventually { !run.images.isEmpty })
        for i in 0..<20 {
            run.client.pointer(down: true, x: i, y: 1)
            run.client.pointer(down: false, x: i, y: 1)
        }
        run.client.pointer(down: true, x: 5, y: 5)
        run.client.pointer(down: false, x: -40, y: 900)     // lifted outside the picture
        run.client.pointer(down: false, x: 5, y: 5)         // nothing is pressed
        let expected = (0..<20).flatMap { [FakeServer.Received.pointer(down: true, x: $0, y: 1), .pointer(down: false, x: $0, y: 1)] }
            + [.pointer(down: true, x: 5, y: 5), .pointer(down: false, x: 0, y: 47)]
        #expect(await eventually { server.pointers.count >= expected.count })
        #expect(server.pointers == expected)
    }

    @Test func leavingMidPressReleasesIt() async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]))
        #expect(await eventually { !run.images.isEmpty })
        run.client.pointer(down: true, x: 5, y: 5)
        await run.stop()
        #expect(await eventually { server.pointers.count == 2 })
        #expect(server.pointers.last == .pointer(down: false, x: 0, y: 0))
    }

    /// A new size ends the session, and at the same moment the app leaves the house.
    @Test func endingTwiceStillReleases() async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        for i in 1...5 {
            let session = try await PanelSession.open(server.panelAddress, expecting: nil, cache: nil, timeout: .seconds(2))
            session.pointer(down: true, x: 5, y: 5)
            session.close()
            session.close()
            session.pointer(down: true, x: 6, y: 6)         // too late
            #expect(await eventually(1) { server.pointers.count == 2 * i })
        }
        #expect(server.pointers == (1...5).flatMap { _ in
            [FakeServer.Received.pointer(down: true, x: 5, y: 5), .pointer(down: false, x: 0, y: 0)]
        })
    }

    @Test func aBrokenMessageReleasesWhatIsPressed() async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]))
        #expect(await eventually { !run.images.isEmpty })
        run.client.pointer(down: true, x: 5, y: 5)
        #expect(await eventually { server.pointers.count == 1 })
        server.push(Data([77]))
        #expect(await eventually { server.pointers.last == .pointer(down: false, x: 0, y: 0) })
    }

    // MARK: Trouble

    enum Stall: CaseIterable { case noPicture, halfAPicture, halfACall }

    @Test(arguments: Stall.allCases) func aServerThatStopsHalfWayIsLeft(_ stall: Stall) async throws {
        let server = try await FakeServer { if stall == .noPicture { $0.firstMessage = apiMessage([("Method", "Hello")]) } }
        defer { server.stop() }
        var timing = PanelClient.Timing.test
        timing.stall = .milliseconds(300)
        let run = Run(zones: FixedZones(batches: [[server.zone]]), timing: timing)
        if stall != .noPicture {
            #expect(await eventually { !run.images.isEmpty })
            try await Task.sleep(for: .milliseconds(700))
            #expect(run.sizes.count == 1, "between messages a server may be silent for as long as it likes")
            server.push(stall == .halfACall ? apiMessage([("Method", "Hello")]).prefix(9)
                                            : solidFrame(width: 64, height: 48, color: 7).prefix(20))
        }
        #expect(await eventually(3) { run.sizes.count >= 2 })
        #expect(run.problems.first == "timedOut")
    }

    @Test func failuresAreRetriedMoreAndMoreSlowly() async throws {
        let server = try await FakeServer { $0.firstMessage = Data([77]) }
        defer { server.stop() }
        var timing = PanelClient.Timing.test
        timing.retry = [.milliseconds(100), .seconds(5)]
        let run = Run(zones: FixedZones(batches: [[server.zone]]), timing: timing)
        #expect(await eventually { server.state.withLock { $0.connectionCount } >= 2 })
        try await Task.sleep(for: .milliseconds(700))
        #expect(server.state.withLock { $0.connectionCount } == 2)
        #expect(run.problems.count <= 2)
    }

    @Test func anAbsurdlyLongPanelNameIsRefused() async throws {
        let server = try await FakeServer { $0.name = String(repeating: "x", count: 5000); $0.silentDiscovery = true }
        defer { server.stop() }
        let run = Run(zones: NoZones(), memory: TestMemory(saved(server)), panel: .test(100, 80))
        #expect(await eventually { !run.problems.isEmpty })
        #expect(run.problems.first == "messageTooLong")
    }

    @Test func anEndlessCallEndsTheConnection() async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]))
        #expect(await eventually { !run.images.isEmpty })
        let value = String(repeating: "x", count: 30_000)
        server.push(apiMessage((0..<20).map { ("Field\($0)", value) }))
        #expect(await eventually { run.problems.first == "messageTooLong" })
        #expect(run.calls.isEmpty)
    }

    @Test(arguments: [
        Data([77, 1, 2, 3]),                                        // an unknown message
        solidFrame(x: 60, width: 64, height: 48, color: 1),         // a rectangle outside the picture
        Data([101, 1, 0xff, 0xff, 0xff, 0xff, 0, 0, 0, 0]),         // an absurd length
        cachedFrameMessage(Data([9, 9, 9]), included: true),        // a frame that is not one
    ]) func aBrokenMessageReconnects(_ message: Data) async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]), cache: FrameCache(folder: temporaryFolder()))
        #expect(await eventually { !run.images.isEmpty })
        server.push(message)
        #expect(await eventually { run.sizes.count == 2 && run.images.count == 2 })
    }

    @Test func aCutConnectionReconnects() async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]))
        #expect(await eventually { !run.images.isEmpty })
        // In the middle of a frame.
        server.push(solidFrame(width: 64, height: 48, color: 7).prefix(20))
        server.dropConnections()
        #expect(await eventually { run.images.count == 2 })
    }

    @Test func aServerThatAcceptsAndStaysSilentIsGivenUp() async throws {
        let listener = try NWListener(using: .tcp)
        listener.newConnectionHandler = { $0.start(queue: .global()) }
        listener.start(queue: .global())
        defer { listener.cancel() }
        #expect(await eventually { (listener.port?.rawValue ?? 0) != 0 })
        let run = Run(zones: NoZones(), memory: TestMemory(SavedZone(
            panel: HostPort(host: "127.0.0.1", port: listener.port!.rawValue),
            query: PanelDescription.test(100, 80).query(for: "House"), served: PanelDescription.test().served(as: "Test"))))
        #expect(await eventually(8) { !run.problems.isEmpty })
        #expect(run.problems.first?.contains("zoneNotFound") == false, "the port was tried")
    }

    @Test func stoppingEndsPromptly() async throws {
        let server = try await FakeServer { $0.silentDiscovery = true }
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]))
        #expect(await eventually { server.state.withLock { !$0.queries.isEmpty } })
        let start = ContinuousClock.now
        await run.stop()
        #expect(ContinuousClock.now - start < .milliseconds(500))
    }

    // MARK: Messages

    @Test func answersTheServersVersionAndReadsEmptyValues() async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]))
        #expect(await eventually { !run.images.isEmpty })
        let call = [("Method", "ServerVersion"), ("Note", ""), ("Version", "2")]
        server.push(apiMessage(call) + solidFrame(width: 64, height: 48, color: 0xABCDEF))
        #expect(await eventually { run.images.count == 2 }, "the message after an empty value is still understood")
        #expect(run.calls == [["Method": "ServerVersion", "Note": "", "Version": "2"]])
        #expect(await eventually { server.received.contains(.api(["Method": "ViewerVersion", "Version": "1", "App": "HomeToucher", "ScreenList": "1"])) })
        #expect(run.sizes.count == 1)
    }

    // MARK: Screen lists

    private static let version = apiMessage([("Method", "ServerVersion"), ("Version", "1"), ("ScreenList", "2")])
    private static let useList = apiMessage([("Method", "UseList")])
    private static func prepare(_ json: String) -> Data { apiMessage([("Method", "PrepareList"), ("List", json)]) }
    private static func list(_ id: String) -> String { #"{"screen": "\#(id)", "items": []}"# }

    /// A connected client whose server knows lists, with its first picture shown.
    private func withLists(_ test: (FakeServer, Run) async throws -> Void) async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]))
        #expect(await eventually { !run.images.isEmpty })
        server.push(Self.version)
        #expect(await eventually { !run.calls.isEmpty })
        try await test(server, run)
    }

    /// Sends a picture and waits for it, so that everything sent before it was handled.
    private func settle(_ server: FakeServer, _ run: Run) async {
        let count = run.images.count
        server.push(solidFrame(width: 64, height: 48, color: 0x445566))
        #expect(await eventually { run.images.count == count + 1 })
    }

    @Test func aListIsUsedWhenTheServerSaysSo() async throws {
        try await withLists { server, run in
            server.push(Self.prepare("""
                {"screen": "a1", "title": "סלון", "language": "he", "later": 1, "items": [
                  {"id": "a1.4", "kind": "text", "rect": [40, 20, 300, 60], "label": "סלון"},
                  {"id": "a1.5", "kind": "hologram", "rect": [0, 0, 1, 1]},
                  {"id": "a1.6", "kind": "button", "rect": [0, 0, 1]},
                  {"id": "a1.9", "kind": "button", "rect": [40, 100, 400, 120], "point": [50, 110], "on": true, "enabled": false,
                   "actions": ["press", "hold", "juggle"], "later": {}},
                  {"id": "a1.9", "kind": "image", "rect": [0, 0, 1, 1]},
                  {"id": "a1.15", "kind": "slider", "rect": [500, 100, 80, 600], "value": "60%", "actions": ["raise", "lower"]}]}
                """))
            await settle(server, run)
            #expect(run.screens.isEmpty, "a prepared list waits")
            server.push(Self.useList)
            #expect(await eventually { run.screens.count == 1 })
            let screen = try #require(run.screens.first ?? nil)
            #expect(screen.id == "a1" && screen.title == "סלון" && screen.language == "he")
            #expect(screen.items == [
                .init(id: "a1.4", kind: .text, frame: CGRect(x: 40, y: 20, width: 300, height: 60), label: "סלון"),
                .init(id: "a1.9", kind: .button, frame: CGRect(x: 40, y: 100, width: 400, height: 120),
                      point: CGPoint(x: 50, y: 110), isOn: true, isEnabled: false, actions: [.press, .hold]),
                .init(id: "a1.15", kind: .slider, frame: CGRect(x: 500, y: 100, width: 80, height: 600),
                      value: "60%", actions: [.raise, .lower]),
            ])
        }
    }

    @Test func onlyThePreparedListIsUsedAndOnlyOnce() async throws {
        try await withLists { server, run in
            server.push(Self.useList)
            server.push(Self.prepare(Self.list("a")) + Self.prepare(Self.list("b")) + Self.useList + Self.useList)
            await settle(server, run)
            #expect(run.screens.map { $0?.id } == ["b"])
            server.push(Self.prepare("{") + Self.useList + Self.useList)
            await settle(server, run)
            #expect(run.screens.map { $0?.id } == ["b", nil], "an unreadable list must not leave the old one beside a new picture")
            server.push(Self.prepare(Self.list("c")) + apiMessage([("Method", "PrepareList")]) + Self.useList)
            await settle(server, run)
            #expect(run.screens.map { $0?.id } == ["b", nil, nil], "sent when a list is too long")
        }
    }

    @Test func aNewConnectionStartsWithoutAList() async throws {
        try await withLists { server, run in
            server.push(Self.prepare(Self.list("a")))
            await settle(server, run)
            server.dropConnections()
            #expect(await eventually { run.sizes.count == 2 })
            #expect(run.client.act(.press, on: "a.1") == nil, "this connection's server has not said that it knows lists")
            #expect(await eventually { run.images.count == 3 })
            server.push(Self.version + Self.useList)
            await settle(server, run)
            #expect(run.screens.isEmpty)
        }
    }

    @Test(arguments: [[], [("ScreenList", "0")]]) func aServerThatDoesNotKnowListsGetsNoActions(_ more: [(String, String)]) async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]))
        #expect(await eventually { !run.images.isEmpty })
        #expect(run.client.act(.press, on: "a.1") == nil)
        server.push(apiMessage([("Method", "ServerVersion"), ("Version", "1"), ("App", "HomeTouch")] + more))
        // A script of the legacy system may send any call.
        server.push(Self.prepare(Self.list("a")) + Self.useList)
        await settle(server, run)
        #expect(run.client.act(.press, on: "a.1") == nil)
        #expect(run.screens.isEmpty)
        #expect(!server.received.contains { if case .api(let call) = $0 { call["Method"] == "DoAction" } else { false } })
    }

    @Test func actionsAreSentAndAnswered() async throws {
        try await withLists { server, run in
            #expect(run.client.act(.press, on: "a1.9") == 1)
            server.push(Self.version)
            await settle(server, run)
            #expect(run.client.act(.lower, on: "a1.15") == 2)
            #expect(await eventually {
                server.received.contains(.api(["Method": "DoAction", "Request": "1", "Item": "a1.9", "Action": "press"]))
                    && server.received.contains(.api(["Method": "DoAction", "Request": "2", "Item": "a1.15", "Action": "lower"]))
            })
            server.push(apiMessage([("Method", "ActionResult"), ("Request", "1"), ("Result", "Done")]))
            server.push(apiMessage([("Method", "ActionResult"), ("Request", "2"), ("Result", "Refused"), ("Reason", "gone")]))
            server.push(apiMessage([("Method", "ActionResult"), ("Result", "Done")]))
            await settle(server, run)
            #expect(run.answers.map(\.request) == [1, 2])
            #expect(run.answers.map(\.refusal) == [nil, "gone"])
        }
    }

    @Test func readingIsReportedAtMostOnceASecond() async throws {
        func reports(_ server: FakeServer) -> Int { server.received.count { $0 == .api(["Method": "Activity"]) } }
        try await withLists { server, run in
            for _ in 1...5 { run.client.reportReading() }
            // Sent after them on the same connection.
            run.client.pointer(down: true, x: 1, y: 1)
            #expect(await eventually { !server.pointers.isEmpty })
            #expect(reports(server) == 1)
            try await Task.sleep(for: .milliseconds(1050))
            run.client.reportReading()
            #expect(await eventually { reports(server) == 2 })
        }
        let old = try await FakeServer()
        defer { old.stop() }
        let run = Run(zones: FixedZones(batches: [[old.zone]]))
        #expect(await eventually { !run.images.isEmpty })
        run.client.reportReading()
        run.client.pointer(down: true, x: 1, y: 1)
        #expect(await eventually { !old.pointers.isEmpty })
        #expect(reports(old) == 0, "an old server closes the connection on a call it does not know")
    }

    @Test func offeredFramesAreFetchedOnceAndThenCached() async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        let folder = temporaryFolder()
        let run = Run(zones: FixedZones(batches: [[server.zone]]), cache: FrameCache(folder: folder))
        #expect(await eventually { !run.images.isEmpty })
        #expect(server.received.first == .encodings([5, 0, 102, 101]))
        let picture = solidFrame(width: 64, height: 48, color: 0x998877)

        server.push(cachedFrameMessage(picture, included: false))
        #expect(await eventually { server.received.contains(.sendFrameData) })
        server.push(cachedFrameMessage(picture, included: true))
        #expect(await eventually { run.images.count == 2 })

        server.push(cachedFrameMessage(picture, included: false))
        try #require(await eventually { run.images.count == 3 })
        #expect(server.received.filter { $0 == .sendFrameData }.count == 1)
        #expect(color(run.images[2], 10, 10) == 0x998877)
    }

    @Test func aDamagedCachedFrameIsFetchedAgain() async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        let folder = temporaryFolder()
        let picture = solidFrame(width: 64, height: 48, color: 0x998877)
        let key = FrameKey(length: UInt32(picture.count), hash: xxHash32(picture))
        FrameCache(folder: folder).add(key, picture)
        try solidFrame(width: 64, height: 48, color: 0x111111).write(to: folder.appending(path: key.fileName))

        let run = Run(zones: FixedZones(batches: [[server.zone]]), cache: FrameCache(folder: folder))
        #expect(await eventually { !run.images.isEmpty })
        server.push(cachedFrameMessage(picture, included: false))
        #expect(await eventually { server.received.contains(.sendFrameData) })
        #expect(run.images.count == 1, "the wrong picture is never shown")
    }
}
