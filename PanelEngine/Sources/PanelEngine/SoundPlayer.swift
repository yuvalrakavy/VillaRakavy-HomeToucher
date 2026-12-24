import AVFoundation
import Foundation
import Synchronization

/// What the server is told about a sound it sent.
public enum SoundReport: UInt8, Sendable {
    case started = 1
    case ended = 2
    /// It could not start, or could not play to its end.
    case failed = 3
}

/// Plays the sounds a panel receives. Neither call waits, because the picture must not.
public protocol SoundOutput: Sendable {
    /// Plays an MP3 instead of the one before, about which nothing more is reported.
    func play(_ mp3: Data, report: @escaping @Sendable (SoundReport) -> Void)
    /// Ends the sound, if there is one. Nothing more is reported about it.
    func stop()
}

/// Plays on this device, also with the silent switch on. Other audio is lowered meanwhile.
public actor SoundPlayer: SoundOutput {
    private struct Playing {
        let number: Int
        let player: AVAudioPlayer
        let delegate: Delegate              // the player does not keep it
        let report: @Sendable (SoundReport) -> Void
    }

    private enum Wish: Sendable {
        case play(Data, @Sendable (SoundReport) -> Void)
        case stop
    }

    /// Starting audio can take a noticeable time, so it has a queue of its own. The queue also keeps the calls in order.
    /// All players share it: AVAudioPlayer crashes when two are created at the same moment.
    private static let queue = DispatchSerialQueue(label: "SoundPlayer")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { Self.queue.asUnownedSerialExecutor() }

    /// The latest call, until the queue gets to it. Sounds may come faster than they can start.
    private let wish = Mutex<Wish?>(nil)
    private let volume: Float
    private var playing: Playing?
    private var count = 0

    /// `volume` is relative to the device's own.
    public init(volume: Float = 1) {
        self.volume = volume
        #if os(iOS)
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            // A call or an alarm. The sound is not resumed: a message is of little use when it is late.
            guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue
            else { return }
            self?.enqueue { $0.finish(.failed) }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereLostNotification, object: nil, queue: nil) { [weak self] _ in
            self?.enqueue { $0.finish(.failed) }
        }
        #endif
    }

    public nonisolated func play(_ mp3: Data, report: @escaping @Sendable (SoundReport) -> Void) {
        ask(.play(mp3, report))
    }

    public nonisolated func stop() {
        ask(.stop)
    }

    private nonisolated func ask(_ new: Wish) {
        let isFirst = wish.withLock { wish in
            defer { wish = new }
            return wish == nil
        }
        // Otherwise the queue has not come to the one before, and finds this one in its place.
        if isFirst { enqueue { $0.fulfil() } }
    }

    private func fulfil() {
        let latest = wish.withLock { wish in
            defer { wish = nil }
            return wish
        }
        switch latest {
        case .play(let mp3, let report): start(mp3, report)
        case .stop: finish(nil)
        case nil: break
        }
    }

    private nonisolated func enqueue(_ work: @escaping @Sendable (isolated SoundPlayer) -> Void) {
        Self.queue.async { self.assumeIsolated(work) }
    }

    private func start(_ mp3: Data, _ report: @escaping @Sendable (SoundReport) -> Void) {
        playing?.player.stop()
        playing = nil
        count += 1
        let number = count
        do {
            let player = try AVAudioPlayer(data: mp3, fileTypeHint: AVFileType.mp3.rawValue)
            let delegate = Delegate { [weak self] complete in
                self?.enqueue { if $0.playing?.number == number { $0.finish(complete ? .ended : .failed) } }
            }
            player.delegate = delegate
            player.volume = volume
            #if os(iOS)
            try AVAudioSession.sharedInstance().setCategory(.playback, options: .duckOthers)
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
            playing = Playing(number: number, player: player, delegate: delegate, report: report)
            if player.play() { report(.started) } else { finish(.failed) }
        } catch {
            restoreOtherAudio()
            report(.failed)
        }
    }

    private func finish(_ result: SoundReport?) {
        guard let playing else { return }
        self.playing = nil
        playing.player.stop()
        restoreOtherAudio()
        if let result { playing.report(result) }
    }

    private func restoreOtherAudio() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    private final class Delegate: NSObject, AVAudioPlayerDelegate, Sendable {
        private let onEnd: @Sendable (_ complete: Bool) -> Void
        nonisolated init(onEnd: @escaping @Sendable (Bool) -> Void) { self.onEnd = onEnd }

        func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { onEnd(flag) }
        func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) { onEnd(false) }
    }
}
