import CoreGraphics
import Foundation
import Network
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
        var fields = Properties.unpack(panel.query(for: "House"))
        let digest = fields.removeValue(forKey: "Digest")
        #expect(digest?.wholeMatch(of: /[0-9a-f]{12}/) != nil)
        #expect(fields == ["Name": "Hall", "ScreenWidth": "1206", "ScreenHeight": "2622", "FormFactor": "iPhone",
                           "Device": "iPhone", "Application": "HomeTouch", "SafeTop": "177", "SafeBottom": "0",
                           "SafeLeft": "0", "SafeRight": "0"])
    }

    @Test func theDigestStandsForTheHouseAndEveryField() {
        func digest(_ zone: String = "House", _ change: (inout PanelDescription) -> Void = { _ in }) -> String {
            var panel = PanelDescription.test()
            change(&panel)
            return Properties.unpack(panel.query(for: zone))["Digest"]!
        }
        let all = [
            digest(), digest("Other house"), digest { $0.name = "Hall" }, digest { $0.width += 1 }, digest { $0.height += 1 },
            digest { $0.safeTop = 1 }, digest { $0.safeBottom = 1 }, digest { $0.safeLeft = 1 }, digest { $0.safeRight = 1 },
            digest { $0.formFactor = "iPad" }, digest { $0.device = "iPad" },
        ]
        #expect(Set(all).count == all.count)
        // Fixed for good: another value would restart every panel once.
        #expect(digest() == "4566ab395321")
    }

    @Test func brokenRepliesAreIgnored() {
        let good = Properties.pack([("Server", "10.0.0.1"), ("Port", "5900")])
        #expect(Properties.serverAddress(in: good) == HostPort(host: "10.0.0.1", port: 5900))
        for length in 0..<good.count - 2 { #expect(Properties.serverAddress(in: good.prefix(length)) == nil) }
        #expect(Properties.serverAddress(in: Properties.pack([("Server", "a"), ("Port", "70000")])) == nil)
        #expect(Properties.serverAddress(in: Data(repeating: 0xff, count: 40)) == nil)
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
        #expect(Framebuffer(width: 6016, height: 3384) != nil, "a large external screen")
        #expect(Framebuffer(width: 8192, height: 4096) == nil)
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
        let g = PanelGeometry(picture: CGSize(width: 1000, height: 800), area: CGRect(x: 0, y: 0, width: 402, height: 874), scale: 3)!
        #expect(g.frame.width == 402)
        for point in [CGPoint(x: 200, y: 10), CGPoint(x: 200, y: 860), CGPoint(x: -1, y: 437), CGPoint(x: 403, y: 437)] {
            #expect(g.pixel(at: point) == nil)
        }
        let middle = g.pixel(at: CGPoint(x: 201, y: 437))!
        #expect(abs(middle.x - 500) <= 2 && abs(middle.y - 400) <= 2)
    }

    @Test func aPartOfThePictureIsPlacedWhereItIsTouched() {
        let g = PanelGeometry(picture: CGSize(width: 1000, height: 800), area: CGRect(x: 0, y: 0, width: 402, height: 874), scale: 3)!
        let button = g.place(CGRect(x: 250, y: 600, width: 500, height: 100))
        let first = g.pixel(at: CGPoint(x: button.minX + 0.1, y: button.minY + 0.1))!
        let last = g.pixel(at: CGPoint(x: button.maxX - 0.1, y: button.maxY - 0.1))!
        #expect(first == (250, 600))
        #expect(last == (749, 699))
    }

    @Test(arguments: [(2622, 1206, CGRect(x: 0, y: 0, width: 874, height: 402)),
                      (1000, 800, CGRect(x: 0, y: 0, width: 402, height: 874))])
    func theMiddleOfAPixelIsInThatPixel(_ width: Int, _ height: Int, _ area: CGRect) {
        let g = PanelGeometry(picture: CGSize(width: width, height: height), area: area, scale: 3)!
        let columns = (0..<width).filter { g.pixel(at: g.middle(ofPixel: CGPoint(x: $0, y: 0)))?.x != $0 }
        let rows = (0..<height).filter { g.pixel(at: g.middle(ofPixel: CGPoint(x: 0, y: $0)))?.y != $0 }
        #expect(columns.isEmpty)
        #expect(rows.isEmpty)
    }

    @Test func aPictureOfTheRightSizeIsPixelExact() {
        let g = PanelGeometry(picture: CGSize(width: 1206, height: 2622), area: CGRect(x: 0, y: 0, width: 402, height: 874), scale: 3)!
        #expect(g.frame == CGRect(x: 0, y: 0, width: 402, height: 874))
        #expect(g.pixel(at: .zero)! == (0, 0))
        #expect(g.pixel(at: CGPoint(x: 401.9, y: 873.9))! == (1205, 2621))
    }

    @Test func theLargestSizeIsKept() {
        func area(_ width: CGFloat, _ height: CGFloat, top: CGFloat = 0) -> PanelArea {
            PanelArea(view: CGSize(width: width, height: height), safeTop: top, safeLeft: 0, safeRight: 0, scale: 1)
        }
        let closed = area(594, 466), open = area(951, 669)
        #expect(PanelSize.wanted(in: area(0, 0), known: PanelSize(open)) == nil, "before the first layout")
        #expect(PanelSize.wanted(in: closed, known: nil) == PanelSize(closed))
        #expect(PanelSize.wanted(in: open, known: PanelSize(closed)) == PanelSize(open))
        #expect(PanelSize.wanted(in: closed, known: PanelSize(open)) == PanelSize(open))
        #expect(PanelSize.remembered(after: closed, known: PanelSize(open)) == PanelSize(open))
        #expect(PanelSize.remembered(after: area(0, 0), known: PanelSize(open)) == PanelSize(open))
        // The same size with another safe area: used from the next start, and not learned from a tall window.
        let newer = area(951, 669, top: 20)
        #expect(PanelSize.wanted(in: newer, known: PanelSize(open)) == PanelSize(open))
        #expect(PanelSize.remembered(after: newer, known: PanelSize(open)) == PanelSize(newer))
        #expect(PanelSize.remembered(after: area(669, 951, top: 20), known: PanelSize(open)) == PanelSize(open))
    }

    /// A folded iPhone Duo: 2034 x 1398 pixels with a strip of 252 on one side.
    @Test func turningAFoldedPhoneOverOnlyMovesThePicture() {
        let view = CGSize(width: 678, height: 466)
        let left = PanelArea(view: view, safeLeft: 84, safeRight: 0, scale: 3)
        let right = PanelArea(view: view, safeLeft: 0, safeRight: 84, scale: 3)
        for area in [left, right] {
            #expect((area.width, area.height, area.safeSide) == (1782, 1398, 0))
            let g = PanelGeometry(picture: CGSize(width: 1782, height: 1398), area: area.frame, scale: 3)!
            #expect(g.frame == area.frame, "pixel for pixel")
            #expect(g.pixel(at: area.frame.origin)! == (0, 0))
        }
        #expect(left.frame.minX == 84 && right.frame.minX == 0)
        let g = PanelGeometry(picture: CGSize(width: 1782, height: 1398), area: left.frame, scale: 3)!
        #expect(g.pixel(at: CGPoint(x: 83, y: 10)) == nil, "the strip is not part of the panel")
    }

    @Test func anOrdinaryPhoneFillsItsScreen() {
        let area = PanelArea(view: CGSize(width: 874, height: 402), safeLeft: 62, safeRight: 62, scale: 3)
        #expect((area.width, area.height, area.safeSide) == (2622, 1206, 186))
        #expect(area.frame == CGRect(x: 0, y: 0, width: 874, height: 402))
    }

    @Test func aTallWindowShowsALandscapePanelSmaller() {
        let area = PanelArea(view: CGSize(width: 820, height: 1180), safeTop: 24, safeBottom: 20,
                             safeLeft: 0, safeRight: 0, scale: 2)
        #expect((area.width, area.height) == (2360, 1640), "as on its side")
        #expect((area.safeTop, area.safeBottom, area.safeSide) == (48, 40, 0), "turning the device changes nothing")
        let g = PanelGeometry(picture: CGSize(width: 2360, height: 1640), area: area.frame, scale: 2)!
        #expect(g.frame.width == 820 && abs(g.frame.midY - 592) <= 1, "between the safe edges")
        #expect(g.pixel(at: CGPoint(x: 410, y: g.frame.minY))! == (1180, 0))
    }

    @Test func aPhoneStandingHalfOpenShowsThePictureAboveTheFold() {
        func area(_ width: CGFloat, _ height: CGFloat, fold: CGFloat) -> PanelArea {
            PanelArea(view: CGSize(width: width, height: height), safeLeft: 0, safeRight: 0, fold: fold, scale: 3)
        }
        let upright = area(669, 951, fold: 465)
        #expect((upright.width, upright.height) == (2853, 2007), "folding changes no size, so it does not reconnect")
        let g = PanelGeometry(picture: CGSize(width: 2853, height: 2007), area: upright.frame, scale: 3)!
        #expect(g.frame.maxY <= 465 && g.frame.width > 650)
        #expect(area(951, 669, fold: 300).frame.height == 669, "only a tall window has a standing half")
    }

    @Test func onlyAServerThatSaysSoIsForTests() {
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 1)
        func zone(_ record: [String: String]) -> Zone { Zone(name: "House", endpoint: endpoint, record: record) }
        #expect(zone(["Test": "true"]).isTest)
        #expect(zone(["Test": "false"]).isTest == false)
        #expect(zone(["latitude": "31.5", "longitude": "35"]).isTest == false, "a legacy server is a real house")

        var saved = SavedZone(latitude: 1, longitude: 2)
        saved.learn(zone(["Test": "true"]))
        #expect(saved == SavedZone(latitude: 1, longitude: 2, isTest: true))
        saved.learn(zone([:]))
        #expect(saved == SavedZone(latitude: 1, longitude: 2, isTest: false), "a test server may become a real one")
    }

    /// One such value would keep every home from being saved, because JSON has no way to write it.
    @Test(arguments: ["nan", "inf", "-infinity", "500", "north", ""]) func aPlaceThatIsNoneIsIgnored(_ value: String) {
        let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: 1)
        #expect(Zone(name: "House", endpoint: endpoint, record: ["latitude": value, "longitude": "35"]).latitude == nil)
        #expect(Zone(name: "House", endpoint: endpoint, record: ["latitude": "31", "longitude": value]).longitude == nil)
        let real = Zone(name: "House", endpoint: endpoint, record: ["latitude": "-31.5", "longitude": "179.9"])
        #expect(real.latitude == -31.5 && real.longitude == 179.9)
    }

    @Test func adviceNamesTheLikeliestReason() {
        func advice(network: Bool = true, wifi: Bool = true,
                    allowed: Bool = true, found: [String] = ["Other"]) -> ConnectionAdvice {
            ConnectionAdvice(zone: "House", hasNetwork: network, hasWiFi: wifi, mayUseLocalNetwork: allowed, found: found)
        }
        #expect(advice(network: false, allowed: false) == .noNetwork)
        #expect(advice(allowed: false) == .localNetworkNotAllowed)
        #expect(advice(found: ["Other", "House"]) == .panelNotAnswering)
        #expect(advice(wifi: false) == .away)
        #expect(advice() == .notFound)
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

    @Test func cacheTakesNoFrameThatIsNotWhatItSays() {
        let cache = FrameCache(folder: temporaryFolder())
        cache.add(FrameKey(length: 3, hash: 1), Data([1, 2, 3]))
        #expect(cache.size == 0)
    }

    @Test func cacheKnowsAfterALaunchWhatWasUsedLast() async throws {
        let folder = temporaryFolder()
        let frames = (0..<3).map { Data(repeating: UInt8($0), count: 100) }
        let keys = frames.map { FrameKey(length: 100, hash: xxHash32($0)) }
        let first = FrameCache(folder: folder, limit: 250)
        for i in 0..<2 {
            first.add(keys[i], frames[i])
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = first.get(keys[0])
        let second = FrameCache(folder: folder, limit: 250)
        second.add(keys[2], frames[2])
        #expect(second.get(keys[1]) == nil)
        #expect(second.get(keys[0]) != nil)
    }
}
