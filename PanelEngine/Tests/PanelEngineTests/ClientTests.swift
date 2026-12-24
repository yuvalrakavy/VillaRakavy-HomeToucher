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
    @Test(arguments: [FakeServer.Kind.legacy, .store]) func fallsBackToTheRememberedPort(_ kind: FakeServer.Kind) async throws {
        let server = try await FakeServer(kind) { $0.silentDiscovery = true }
        defer { server.stop() }
        let run = Run(zones: NoZones(), memory: TestMemory(saved(server)), panel: .test(100, 80))
        #expect(await eventually { !run.images.isEmpty })
        #expect(server.state.withLock { !$0.queries.isEmpty })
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
        let server = try await FakeServer(.store) { $0.silentDiscovery = true }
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
        let run = Run(zones: FixedZones(batches: [[server.zone]]))
        #expect(await eventually { !run.images.isEmpty })
        // Folding reports several sizes on the way. Only the last one counts.
        for width in [70, 80, 90] {
            await run.client.update(.test(width, 60))
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(await eventually { run.images.last?.width == 90 })
        #expect(run.sizes == [CGSize(width: 64, height: 48), CGSize(width: 90, height: 60)])
        let asked = Set(server.state.withLock { $0.queries.compactMap { $0["ScreenWidth"] } })
        #expect(asked == ["64", "90"], "a legacy server restarts for every size it is asked for")
        #expect(run.problems.isEmpty)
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

    // MARK: Trouble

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
        #expect(await eventually { server.received.contains(.api(["Method": "ViewerVersion", "Version": "1", "App": "HomeToucher"])) })
        #expect(run.sizes.count == 1)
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
        #expect(await eventually { run.images.count == 3 })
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
