import Foundation
import Synchronization
import Testing
@testable import PanelEngine

@Suite(.timeLimit(.minutes(1))) struct SoundTests {
    // MARK: The protocol

    @Test func aDeviceThatPlaysSoundSaysSoInBothPlaces() async throws {
        let server = try await FakeServer()
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]), sound: FakeSound())
        #expect(await eventually { !run.images.isEmpty && !server.received.isEmpty })
        #expect(server.received.first == .encodings([5, 0, 102, 103]))
        #expect(server.state.withLock { $0.queries.first?["CanPlaySound"] } == "true")

        // A new size must not lose it.
        await run.client.update(.test(100, 80))
        #expect(await eventually { server.state.withLock { $0.queries.last?["ScreenWidth"] } == "100" })
        #expect(server.state.withLock { $0.queries.last?["CanPlaySound"] } == "true")
    }

    @Test func playsStopsAndReports() async throws {
        let server = try await FakeServer(), sound = FakeSound()
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]), sound: sound)
        #expect(await eventually { !run.images.isEmpty })
        let mp3 = Data((0..<3000).map { UInt8(truncatingIfNeeded: $0) })
        let message = soundMessage(0x01020304, mp3)
        server.push(message.prefix(700))
        server.push(message.dropFirst(700) + solidFrame(width: 64, height: 48, color: 0x445566))
        #expect(await eventually { run.images.count == 2 }, "the picture goes on while the sound plays")
        #expect(sound.calls == [.play(mp3)])
        sound.report(.started)
        sound.report(.ended)
        #expect(await eventually { server.received.count(where: Self.isReport) == 2 })
        #expect(server.received.filter(Self.isReport) == [.sound(request: 0x01020304, status: 1),
                                                          .sound(request: 0x01020304, status: 2)])

        server.push(Data([0xC9]))
        #expect(await eventually { sound.calls == [.play(mp3), .stop] })
    }

    @Test func aLostConnectionStopsTheSound() async throws {
        let server = try await FakeServer(), sound = FakeSound()
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]), sound: sound)
        #expect(await eventually { !run.images.isEmpty })
        server.push(soundMessage(1, Data([1])))
        #expect(await eventually { sound.calls.count == 1 })
        server.dropConnections()
        #expect(await eventually { sound.calls.last == .stop })
    }

    @Test func aSoundAboveTheLimitEndsTheConnection() async throws {
        let server = try await FakeServer(), sound = FakeSound()
        defer { server.stop() }
        let run = Run(zones: FixedZones(batches: [[server.zone]]), sound: sound)
        #expect(await eventually { !run.images.isEmpty })
        server.push(soundMessage(1, Data(), count: 4 * 1024 * 1024 + 1))
        #expect(await eventually { run.problems.first == "messageTooLong" })
    }

    private static func isReport(_ message: FakeServer.Received) -> Bool {
        if case .sound = message { true } else { false }
    }

    // MARK: The player, at volume zero

    @Test func playsToTheEnd() async {
        let reports = Reports(), player = SoundPlayer(volume: 0)
        let start = ContinuousClock.now
        player.play(tone) { reports.add("a", $0) }
        #expect(await eventually { reports.all.count == 2 })
        #expect(reports.all == ["a started", "a ended"])
        #expect(ContinuousClock.now - start > .milliseconds(350), "not before it was heard")
    }

    @Test(arguments: [Data(), Data("This is not an MP3 file.".utf8)]) func whatCannotBePlayedFails(_ data: Data) async {
        let reports = Reports(), player = SoundPlayer(volume: 0)
        player.play(data) { reports.add("bad", $0) }
        #expect(await eventually { !reports.all.isEmpty })
        // The player is still good for the next one.
        player.play(tone) { reports.add("good", $0) }
        #expect(await eventually { reports.all.count == 3 })
        #expect(reports.all == ["bad failed", "good started", "good ended"])
    }

    @Test func aNewSoundReplacesAndAStopEndsQuietly() async {
        let reports = Reports(), player = SoundPlayer(volume: 0)
        player.play(tone) { reports.add("a", $0) }
        #expect(await eventually { reports.all.count == 1 })
        player.play(tone + tone + tone + tone) { reports.add("b", $0) }
        #expect(await eventually { reports.all.count == 2 })
        let start = ContinuousClock.now
        #expect(await eventually { reports.all.count == 3 })
        #expect(ContinuousClock.now - start > .milliseconds(1200), "the end of the first is not taken for its own")
        player.play(tone) { reports.add("c", $0) }
        #expect(await eventually { reports.all.count == 4 })
        player.stop()
        try? await Task.sleep(for: .milliseconds(700))      // longer than the tone
        #expect(reports.all == ["a started", "b started", "b ended", "c started"])
    }

    /// A server that sends sounds faster than they can start must not leave a queue of them behind.
    @Test(arguments: [false, true]) func onlyTheLatestSoundWaits(stops: Bool) async throws {
        let reports = Reports(), player = SoundPlayer(volume: 0)
        for i in 0..<100 { player.play(tone) { reports.add("\(i)", $0) } }
        if stops { player.stop() }
        try await Task.sleep(for: .seconds(1.5))
        #expect(reports.all.count(where: { $0.hasSuffix("started") }) < 20)
        #expect(reports.all.contains("99 ended") == !stops)
        #expect(reports.all.count(where: { $0.hasSuffix("ended") }) == (stops ? 0 : 1))
    }
}

private final class Reports: Sendable {
    private let list = Mutex<[String]>([])
    var all: [String] { list.withLock { $0 } }
    func add(_ name: String, _ report: SoundReport) { list.withLock { $0.append("\(name) \(report)") } }
}

private final class FakeSound: SoundOutput {
    enum Call: Equatable { case play(Data), stop }
    private struct State {
        var calls: [Call] = []
        var report: (@Sendable (SoundReport) -> Void)?
    }
    private let state = Mutex(State())
    var calls: [Call] { state.withLock { $0.calls } }
    func report(_ report: SoundReport) { state.withLock { $0.report }?(report) }

    func play(_ mp3: Data, report: @escaping @Sendable (SoundReport) -> Void) {
        state.withLock {
            $0.calls.append(.play(mp3))
            $0.report = report
        }
    }
    func stop() { state.withLock { $0.calls.append(.stop) } }
}

/// An MP3 of 0.4 seconds.
private let tone = Data(base64Encoded: """
    //MYxAAFIALeYUMAAbayBSasPDw8PfA+s93mfuOHh//4hUkv//MYxAIFeGrEAZAwAS8Y12HJBvAM4FsSHAri0ZN3iN40A7AU//MYxAMFMFauQd
    MAAQB/VqMnRGdBEAC5hlhmRjSyKhgAIZeR//MYxAUEgFqSAAB2CtaZX0AI4HH0ptLljdr8+XYg6a0AuApg//MYxAoHaGJcAAdwLUCAZM7IavC8
    YKgeWTNnkhm3nLatq6k4//MYxAMFqF5oAAJ4JX4QxceCAGqQnBAwPpVkAiT+oblSEgDl//MYxAMDyFqg4AI0RqSgGhWKLGbVKrdELNUSgNFMC4
    pmjXSR//MYxAoDmF6o4AHyRoa3S3uqEtdwnwMKTlxSpBd2AgwD1PkU//MYxBIC8FagoAByQiCAeGxmkjX3tYZ6m26CHcEDI3G3Ipr6//MYxB0D
    uFqtgAGyRgk5+888/1/4UlJOStPc0ZQBjGCWm4R6//MYxCUDaFqYIAB0QsUnI/Q8fx0AA8fmHxcorynxCcNXIrwF//MYxC4IuGKUYVoAAYeBmk
    NeAWAlC4X4sisRnf5CQAs30hIs//MYxCIJCKacAZRQAN/GKkxBTUU0LjCqqqqqqqqqqqqqqqqq//MYxBQAAANIAcAAAKqqqqqqqqqqqqqqqqqq
    qqqqqqqqqqqq
    """, options: .ignoreUnknownCharacters)!
