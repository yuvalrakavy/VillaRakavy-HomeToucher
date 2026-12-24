import CoreGraphics
import Foundation
import Synchronization

public enum SessionError: Error, Equatable {
    case notAPanelServer
    case rejected(String)
    case wrongPanel
    case badPictureSize
    case messageTooLong
    case unknownMessage(UInt8)
}

enum SessionEvent: Sendable {
    case image(CGImage, changed: CGRect)
    case api([String: String])
    /// What is on the screen from now on. Nil when the server's list cannot be read.
    case screen(PanelScreen?)
    case actionResult(request: Int, refusal: String?)
    case play(request: UInt32, mp3: Data)
    case stopSound
}

/// One connection to a panel's server, from handshake to disconnect (RFB 3.8 with the HomeTouch additions).
actor PanelSession {
    private enum Message {
        static let frameUpdate: UInt8 = 0
        static let api: UInt8 = 100
        static let cachedFrame: UInt8 = 101
        static let sound: UInt8 = 0xC8
        static let stopSound: UInt8 = 0xC9
    }

    /// Far above any real screen, and low enough that a broken length cannot fill the memory.
    private static let maxFrameBytes = Framebuffer.maxPixels * 4 + 1024 * 1024
    /// The protocol's limit.
    private static let maxSoundBytes = 4 * 1024 * 1024
    private static let maxCallBytes = 1024 * 1024

    private struct Finger {
        /// Whether the server believes a finger is down.
        var isDown = false
        /// The session has ended, and its last release is sent.
        var isOver = false
    }

    /// A list that came and is not in use yet.
    private enum Prepared { case nothing, screen(PanelScreen), unreadable }

    private let connection: PanelConnection
    private let cache: FrameCache?
    private let picture: Framebuffer
    private let layout: PixelLayout
    private var buffer: ByteBuffer
    private let finger = Mutex(Finger())
    /// How long the server may take to go on, while this device waits for the rest of something.
    private var stall = Duration.seconds(30)
    private var hadUpdate = false
    private var prepared = Prepared.nothing
    /// The number of the latest action. Nil until the server says that it knows screen lists.
    private let lastRequest = Mutex<Int?>(nil)
    private let lastActivity = Mutex<ContinuousClock.Instant?>(nil)

    nonisolated let served: ServedPanel
    nonisolated var width: Int { served.width }
    nonisolated var height: Int { served.height }

    /// Connects and completes the handshake. With `expected`, the server must serve exactly that.
    static func open(_ address: HostPort, expecting expected: ServedPanel?, cache: FrameCache?,
                     timeout: Duration) async throws -> PanelSession {
        let connection = PanelConnection(address)
        // One limit for connecting and the handshake together: a server may accept and then say nothing.
        let limit = Task {
            try await Task.sleep(for: timeout)
            connection.close()
        }
        defer { limit.cancel() }
        do {
            try await connection.open(timeout: timeout)
            return try await withTaskCancellationHandler {
                try await handshake(connection, expecting: expected, cache: cache)
            } onCancel: {
                connection.close()
            }
        } catch {
            connection.close()
            throw error
        }
    }

    private static func handshake(_ connection: PanelConnection, expecting expected: ServedPanel?,
                                  cache: FrameCache?) async throws -> PanelSession {
        var buffer = ByteBuffer()
        func need(_ n: Int) async throws {
            while buffer.count < n { buffer.append(try await connection.receive()) }
        }
        func reason() async throws -> String {
            try await need(4)
            let length = Int(buffer.u32())
            guard length <= 4096 else { throw SessionError.messageTooLong }
            try await need(length)
            return String(decoding: buffer.data(length), as: UTF8.self)
        }

        try await need(12)
        guard buffer.data(12).starts(with: Data("RFB ".utf8)) else { throw SessionError.notAPanelServer }
        connection.send(Data("RFB 003.008\n".utf8))

        try await need(1)
        let methods = Int(buffer.u8())
        guard methods > 0 else { throw SessionError.rejected(try await reason()) }
        try await need(methods)
        buffer.skip(methods)
        connection.send(Data([1]))      // no authentication

        try await need(4)
        guard buffer.u32() == 0 else { throw SessionError.rejected(try await reason()) }
        connection.send(Data([1]))      // share the panel with other viewers

        try await need(24)
        let width = Int(buffer.u16()), height = Int(buffer.u16())
        let layout = PixelLayout(&buffer)
        let nameLength = Int(buffer.u32())
        guard nameLength <= 4096 else { throw SessionError.messageTooLong }
        try await need(nameLength)
        let served = ServedPanel(name: buffer.data(nameLength), width: width, height: height)
        if let expected, served != expected { throw SessionError.wrongPanel }
        guard let picture = Framebuffer(width: width, height: height) else { throw SessionError.badPictureSize }
        return PanelSession(connection, cache, served, picture, layout, buffer)
    }

    private init(_ connection: PanelConnection, _ cache: FrameCache?, _ served: ServedPanel, _ picture: Framebuffer,
                 _ layout: PixelLayout, _ buffer: ByteBuffer) {
        self.connection = connection
        self.cache = cache
        self.picture = picture
        self.layout = layout
        self.buffer = buffer
        self.served = served
    }

    /// Serves the connection until it ends, which is always reported as an error.
    /// The server sends sounds only with `playsSound`. It is given up when it is silent for as long as `stall` in
    /// the middle of a message or before the first update. After that it may be silent between messages.
    func run(playsSound: Bool, stall: Duration, _ onEvent: @Sendable (SessionEvent) async -> Void) async throws {
        self.stall = stall
        let keepalive = Task { [connection] in
            while true {
                try await Task.sleep(for: .seconds(300))
                connection.send(Data([6, 0, 0, 0, 0, 0, 0, 0]))     // an empty clipboard, ignored by both servers
            }
        }
        defer {
            keepalive.cancel()
            close()
        }
        try await withTaskCancellationHandler {
            sendEncodings(playsSound: playsSound)
            requestUpdate(incremental: false)
            while true { try await handleMessage(onEvent) }
        } onCancel: {
            close()
        }
    }

    /// Ends the session. A finger that is down is lifted first, so no control stays pressed. Several reasons may
    /// end a session at the same moment: only the first call counts, so that the others do not cut the release off.
    nonisolated func close() {
        let before = finger.withLock { finger in
            defer { finger = Finger(isOver: true) }
            return finger
        }
        guard !before.isOver else { return }
        if before.isDown {
            connection.close(after: Self.pointer(down: false, x: 0, y: 0))
        } else {
            connection.close()
        }
    }

    /// Reports a finger going down on, moving over, or leaving a pixel. Calls are sent in order.
    nonisolated func pointer(down: Bool, x: Int, y: Int) {
        finger.withLock { finger in
            guard !finger.isOver, down || finger.isDown else { return }     // no release without a press
            finger.isDown = down
            // A finger may slide off the picture before it is lifted.
            connection.send(Self.pointer(down: down, x: min(max(x, 0), width - 1), y: min(max(y, 0), height - 1)))
        }
    }

    /// Asks the server to do something with an item of the current list. Returns the number that its answer will have.
    nonisolated func act(_ action: PanelAction, on item: String) -> Int? {
        let request = lastRequest.withLock { last -> Int? in
            last = last.map { $0 + 1 }
            return last
        }
        guard let request else { return nil }
        sendApi([("Method", "DoAction"), ("Request", "\(request)"), ("Item", item), ("Action", action.rawValue)])
        return request
    }

    /// Tells the server that someone is reading the screen without touching it, at most once a second.
    nonisolated func reportReading() {
        guard lastRequest.withLock({ $0 != nil }) else { return }
        let isDue = lastActivity.withLock { last in
            let now = ContinuousClock.now
            if let last, now - last < .seconds(1) { return false }
            last = now
            return true
        }
        if isDue { sendApi([("Method", "Activity")]) }
    }

    /// Answers a play message. The server ignores a report about any sound but its latest.
    nonisolated func report(_ report: SoundReport, for request: UInt32) {
        var message = Data([Message.sound])
        message.put(request)
        message.put(report.rawValue)
        connection.send(message)
    }

    private static func pointer(down: Bool, x: Int, y: Int) -> Data {
        var message = Data([5, down ? 1 : 0])
        message.put(UInt16(clamping: x))
        message.put(UInt16(clamping: y))
        return message
    }

    private func sendEncodings(playsSound: Bool) {
        var encodings: [Int32] = [5, 0, 102]
        if cache != nil { encodings.append(101) }
        if playsSound { encodings.append(103) }
        var message = Data([2, 0])
        message.put(UInt16(encodings.count))
        for encoding in encodings { message.put(encoding) }
        connection.send(message)
    }

    private func requestUpdate(incremental: Bool) {
        var message = Data([3, incremental ? 1 : 0, 0, 0, 0, 0])
        message.put(UInt16(width))
        message.put(UInt16(height))
        connection.send(message)
    }

    private func need(_ n: Int) async throws {
        while buffer.count < n { try await receiveMore(within: stall) }
    }

    /// Without a limit it waits for as long as the connection lives.
    private func receiveMore(within limit: Duration?) async throws {
        guard let limit else {
            buffer.append(try await connection.receive())
            return
        }
        let start = ContinuousClock.now
        let end = Task {
            try await Task.sleep(for: limit)
            close()
        }
        defer { end.cancel() }
        do {
            buffer.append(try await connection.receive())
        } catch {
            throw ContinuousClock.now - start >= limit ? ConnectionError.timedOut : error
        }
    }

    private func handleMessage(_ onEvent: @Sendable (SessionEvent) async -> Void) async throws {
        if buffer.count == 0 { try await receiveMore(within: hadUpdate ? nil : stall) }
        switch buffer.u8() {
        case Message.frameUpdate:
            var decoder = FrameDecoder(layout: layout)
            while try !decoder.decode(&buffer, into: picture) { try await receiveMore(within: stall) }
            await show(decoder.changed, onEvent)
            requestUpdate(incremental: true)

        case Message.cachedFrame:
            try await need(9)
            let included = buffer.u8() != 0
            let key = FrameKey(length: buffer.u32(), hash: buffer.u32())
            guard included else {
                if let data = cache?.get(key), let changed = apply(data) {
                    await show(changed, onEvent)
                    requestUpdate(incremental: true)
                } else {
                    connection.send(Data([101]))        // not stored here: ask for the data
                }
                return
            }
            guard key.length <= Self.maxFrameBytes else { throw SessionError.messageTooLong }
            try await need(Int(key.length))
            let data = buffer.data(Int(key.length))
            guard let changed = apply(data) else { throw SessionError.notAPanelServer }
            cache?.add(key, data)
            await show(changed, onEvent)
            requestUpdate(incremental: true)

        case Message.api:
            try await need(1)
            buffer.skip(1)
            var call: [String: String] = [:]
            var room = Self.maxCallBytes
            // Only an empty name ends the list. A value may be empty.
            while let name = try await text(&room), !name.isEmpty { call[name] = try await text(&room) ?? "" }
            await handle(call, onEvent)

        case Message.sound:
            try await need(8)
            let request = buffer.u32(), length = Int(buffer.u32())
            guard length <= Self.maxSoundBytes else { throw SessionError.messageTooLong }
            try await need(length)
            await onEvent(.play(request: request, mp3: buffer.data(length)))

        case Message.stopSound:
            await onEvent(.stopSound)

        case let other:
            // Its length is unknown, so nothing after it can be read.
            throw SessionError.unknownMessage(other)
        }
    }

    private func handle(_ call: [String: String], _ onEvent: @Sendable (SessionEvent) async -> Void) async {
        let knowsLists = lastRequest.withLock { $0 != nil }
        switch call["Method"] {
        case "ServerVersion":
            // A later version still knows this one.
            if let version = call["ScreenList"].flatMap({ Int($0) }), version >= 1, !knowsLists { lastRequest.withLock { $0 = 0 } }
            sendApi([("Method", "ViewerVersion"), ("Version", "1"), ("App", "HomeToucher"), ("ScreenList", "1")])
            await onEvent(.api(call))
        case "PrepareList" where knowsLists:
            prepared = PanelScreen(json: call["List"] ?? "").map { .screen($0) } ?? .unreadable
        case "UseList" where knowsLists:
            defer { prepared = .nothing }
            switch prepared {
            case .nothing: break
            case .screen(let screen): await onEvent(.screen(screen))
            // The list in use belongs to the picture before this one.
            case .unreadable: await onEvent(.screen(nil))
            }
        case "ActionResult" where knowsLists:
            guard let request = call["Request"].flatMap({ Int($0) }) else { return }
            await onEvent(.actionResult(request: request, refusal: call["Result"] == "Done" ? nil : call["Reason"] ?? ""))
        default:
            await onEvent(.api(call))
        }
    }

    private func show(_ changed: CGRect, _ onEvent: @Sendable (SessionEvent) async -> Void) async {
        hadUpdate = true
        guard !changed.isNull, let image = picture.makeImage() else { return }
        await onEvent(.image(image, changed: changed))
    }

    /// Draws a complete frame update message. Nil when it is damaged.
    private func apply(_ data: Data) -> CGRect? {
        var frame = ByteBuffer(data)
        var decoder = FrameDecoder(layout: layout)
        guard frame.count > 0, frame.u8() == Message.frameUpdate,
              (try? decoder.decode(&frame, into: picture)) == true else { return nil }
        return decoder.changed
    }

    /// `room` is what the rest of the message may still take.
    private func text(_ room: inout Int) async throws -> String? {
        try await need(2)
        let length = Int(buffer.u16()) * 2
        room -= 2 + length
        guard room >= 0 else { throw SessionError.messageTooLong }
        try await need(length)
        return String(data: buffer.data(length), encoding: .utf16BigEndian)
    }

    private nonisolated func sendApi(_ parameters: [(String, String)]) {
        var message = Data([Message.api, 0])
        for (name, value) in parameters {
            for text in [name, value] {
                message.put(UInt16(text.utf16.count))
                for unit in text.utf16 { message.put(unit) }
            }
        }
        message.put(UInt16(0))
        connection.send(message)
    }
}
