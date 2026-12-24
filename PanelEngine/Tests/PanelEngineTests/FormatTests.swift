import CoreGraphics
import Foundation
import Testing
@testable import PanelEngine

private func layout() -> PixelLayout {
    var format = ByteBuffer(serverInit(width: 1, height: 1, name: ""))
    format.skip(4)
    return PixelLayout(&format)
}

/// Decodes a message, delivering it in pieces of `chunk` bytes.
private func decode(_ message: Data, into picture: Framebuffer, chunk: Int = .max) throws -> Bool {
    var decoder = FrameDecoder(layout: layout())
    var buffer = ByteBuffer()
    var rest = message.dropFirst()
    while !rest.isEmpty {
        buffer.append(Data(rest.prefix(chunk)))
        rest = rest.dropFirst(chunk)
        if try decoder.decode(&buffer, into: picture) { return true }
    }
    return false
}

/// The picture's memory holds red in the lowest byte.
private func rgb(_ picture: Framebuffer, _ x: Int, _ y: Int) -> UInt32 {
    let p = picture[x, y]
    return (p & 0xff) << 16 | (p & 0xff00) | (p >> 16) & 0xff
}

@Suite struct FormatTests {
    @Test func queryHasTheFieldsBothServersRead() {
        var panel = PanelDescription.test(1206, 2622, name: "Hall")
        panel.safeTop = 177
        let fields = Properties.unpack(panel.query)
        #expect(fields == ["Name": "Hall", "ScreenWidth": "1206", "ScreenHeight": "2622", "FormFactor": "iPhone",
                           "Device": "iPhone", "Application": "HomeTouch", "SafeTop": "177", "SafeBottom": "0",
                           "SafeLeft": "0", "SafeRight": "0"])
    }

    @Test func brokenRepliesAreIgnored() {
        let good = Properties.pack([("Server", "10.0.0.1"), ("Port", "5900")])
        #expect(Properties.serverAddress(in: good) == HostPort(host: "10.0.0.1", port: 5900))
        for length in 0..<good.count - 2 { #expect(Properties.serverAddress(in: good.prefix(length)) == nil) }
        #expect(Properties.serverAddress(in: Properties.pack([("Server", "a"), ("Port", "70000")])) == nil)
        #expect(Properties.serverAddress(in: Data(repeating: 0xff, count: 40)) == nil)
    }

    @Test func recognisesItsOwnNameOnly() {
        let panel = PanelDescription.test(name: "Yuval\u{2019}s iPhone")
        #expect(panel.matches(handshakeName: Data("Yuval\u{2019}s iPhone".utf8)))
        #expect(panel.matches(handshakeName: Data("Yuval".utf8) + [0x92] + Data("s iPhone".utf8)), "Windows code page")
        #expect(panel.matches(handshakeName: Data("HomeTouch".utf8)), "the Store until it sends names")
        #expect(!panel.matches(handshakeName: Data("Kitchen".utf8)))
        #expect(!panel.matches(handshakeName: Data("Yuval\u{2019}s iPad".utf8)))
        // With no ASCII character, nothing could be compared, so it must not pass as a match.
        #expect(!PanelDescription.test(name: "סלון").matches(handshakeName: Data("Hall".utf8)))
    }

    @Test func hashMatchesTheReference() {
        // Published xxHash32 values, seed 0.
        #expect(xxHash32(Data()) == 0x02CC_5D05)
        #expect(xxHash32(Data("a".utf8)) == 0x550D_7456)
        #expect(xxHash32(Data("abc".utf8)) == 0x32D1_53FF)
        #expect(xxHash32(Data("Nobody inspects the spammish repetition".utf8)) == 0xE229_3B2F)
    }

    // MARK: Pictures

    /// Every Hextile feature in one update, in pieces of every awkward size.
    @Test(arguments: [1, 2, 3, 7, 64, Int.max]) func decodesInPieces(chunk: Int) throws {
        // 20x18: four tiles, three of them partial.
        var body = Data()
        body.append(Data([2 | 4 | 8, 1]).prefix(1) + pixel(0x111111) + pixel(0xFF0000) + Data([1, 0x23, 0x10]))
        body.append(Data([8 | 16, 1]) + pixel(0x00FF00) + Data([0x00, 0xFF]))   // larger than its 4-wide tile
        body.append(Data([1]) + (0..<32).reduce(Data()) { d, _ in d + pixel(0x0000FF) })
        body.append(Data([0]))
        let raw = (0..<4).reduce(Data()) { d, i in d + pixel(UInt32(i) * 0x010101) }
        let message = frame([(2, 1, 20, 18, 5, body), (0, 0, 2, 2, 0, raw)])

        let picture = Framebuffer(width: 24, height: 20)!
        #expect(try decode(message, into: picture, chunk: chunk))
        #expect(rgb(picture, 2, 1) == 0x111111)
        #expect(rgb(picture, 4, 4) == 0xFF0000 && rgb(picture, 5, 4) == 0xFF0000 && rgb(picture, 6, 4) == 0x111111)
        #expect(rgb(picture, 18, 1) == 0x00FF00 && rgb(picture, 21, 16) == 0x00FF00)
        #expect(rgb(picture, 22, 1) == 0, "nothing outside the tile")
        #expect(rgb(picture, 2, 17) == 0x0000FF && rgb(picture, 17, 18) == 0x0000FF)
        #expect(rgb(picture, 18, 17) == 0x111111, "background carried over from an earlier tile")
        #expect(rgb(picture, 1, 0) == 0x010101 && rgb(picture, 1, 1) == 0x030303)
    }

    @Test func rejectsRectanglesOutsideThePicture() {
        let picture = Framebuffer(width: 32, height: 32)!
        #expect(throws: FrameError.outsidePicture) {
            try decode(solidFrame(x: 20, width: 16, height: 16, color: 1), into: picture)
        }
        #expect(throws: FrameError.unsupportedEncoding(7)) {
            try decode(frame([(0, 0, 1, 1, 7, Data())]), into: picture)
        }
        #expect(Framebuffer(width: 65535, height: 65535) == nil)
        #expect(Framebuffer(width: 0, height: 10) == nil)
    }

    /// Any bytes at all must end in a picture, an error or a wait for more, never in a crash.
    @Test func survivesRandomBytes() {
        var random = SystemRandomNumberGenerator()
        let picture = Framebuffer(width: 40, height: 40)!
        for _ in 0..<3000 {
            var message = frame([(Int.random(in: 0...20), Int.random(in: 0...20), Int.random(in: 0...20),
                                  Int.random(in: 0...20), Bool.random() ? 5 : 0, Data())])
            message.append(contentsOf: (0..<Int.random(in: 0...400)).map { _ in UInt8.random(in: 0...255, using: &random) })
            _ = try? decode(message, into: picture)
        }
    }

    // MARK: Touch

    @Test func tapsBesideAPictureAreIgnored() {
        // 1000x800 in the middle of an iPhone's 402x874 points at 3x: the case that crashed the old app.
        let g = PanelGeometry(picture: CGSize(width: 1000, height: 800), view: CGSize(width: 402, height: 874), scale: 3)!
        #expect(g.frame.width == 402)
        for point in [CGPoint(x: 200, y: 10), CGPoint(x: 200, y: 860), CGPoint(x: -1, y: 437), CGPoint(x: 403, y: 437)] {
            #expect(g.pixel(at: point) == nil)
        }
        let middle = g.pixel(at: CGPoint(x: 201, y: 437))!
        #expect(abs(middle.x - 500) <= 2 && abs(middle.y - 400) <= 2)
    }

    @Test func aPictureOfTheRightSizeIsPixelExact() {
        let g = PanelGeometry(picture: CGSize(width: 1206, height: 2622), view: CGSize(width: 402, height: 874), scale: 3)!
        #expect(g.frame == CGRect(x: 0, y: 0, width: 402, height: 874))
        #expect(g.pixel(at: .zero)! == (0, 0))
        #expect(g.pixel(at: CGPoint(x: 401.9, y: 873.9))! == (1205, 2621))
    }

    // MARK: Cache

    @Test func cacheReturnsWhatWasStoredAcrossLaunches() {
        let folder = temporaryFolder()
        let data = solidFrame(width: 64, height: 48, color: 0x445566)
        let key = FrameKey(length: UInt32(data.count), hash: xxHash32(data))
        FrameCache(folder: folder).add(key, data)
        #expect(FrameCache(folder: folder).get(key) == data)
        #expect(FrameCache(folder: folder).get(FrameKey(length: 1, hash: 1)) == nil)
    }

    @Test func damagedCacheFilesAreDropped() throws {
        let folder = temporaryFolder()
        let data = solidFrame(width: 64, height: 48, color: 0x445566)
        let key = FrameKey(length: UInt32(data.count), hash: xxHash32(data))
        FrameCache(folder: folder).add(key, data)
        // Same length, one byte wrong: it would still decode, to a wrong picture.
        var wrong = data
        wrong[wrong.count - 1] ^= 1
        try wrong.write(to: folder.appending(path: key.fileName))
        let cache = FrameCache(folder: folder)
        #expect(cache.get(key) == nil)
        #expect(cache.size == 0)
        cache.add(key, data)
        #expect(cache.get(key) == data)
    }

    @Test func cacheWithNoUsableFolderIsHarmless() throws {
        let file = temporaryFolder()
        try Data("not a folder".utf8).write(to: file)
        let cache = FrameCache(folder: file)
        cache.add(FrameKey(length: 1, hash: xxHash32(Data([1]))), Data([1]))
        #expect(cache.get(FrameKey(length: 1, hash: xxHash32(Data([1])))) == nil)
    }

    @Test func cacheKeepsToItsLimitDroppingTheOldest() {
        let cache = FrameCache(folder: temporaryFolder(), limit: 250)
        let frames = (0..<3).map { Data(repeating: UInt8($0), count: 100) }
        let keys = frames.map { FrameKey(length: 100, hash: xxHash32($0)) }
        cache.add(keys[0], frames[0])
        cache.add(keys[1], frames[1])
        _ = cache.get(keys[0])      // now the most recently used
        cache.add(keys[2], frames[2])
        #expect(cache.size == 200)
        #expect(cache.get(keys[1]) == nil)
        #expect(cache.get(keys[0]) != nil && cache.get(keys[2]) != nil)
    }
}
