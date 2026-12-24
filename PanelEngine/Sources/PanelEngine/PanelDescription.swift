import Foundation

/// What this device tells a server about itself in a discovery query.
public struct PanelDescription: Sendable, Equatable {
    public var name: String
    /// Pixels, not points.
    public var width: Int
    public var height: Int
    public var safeTop = 0
    public var safeBottom = 0
    public var safeLeft = 0
    public var safeRight = 0
    public var formFactor: String
    public var device: String

    public init(name: String, width: Int, height: Int, formFactor: String, device: String) {
        self.name = name
        self.width = width
        self.height = height
        self.formFactor = formFactor
        self.device = device
    }

    /// Both servers draw for a size, so only another size needs a new connection.
    func sameSize(as other: PanelDescription) -> Bool { width == other.width && height == other.height }

    var query: Data {
        Properties.pack([
            ("Name", name),
            ("ScreenWidth", String(width)), ("ScreenHeight", String(height)),
            ("FormFactor", formFactor), ("Device", device), ("Application", "HomeTouch"),
            ("SafeTop", String(safeTop)), ("SafeBottom", String(safeBottom)),
            ("SafeLeft", String(safeLeft)), ("SafeRight", String(safeRight)),
        ])
    }

    /// Whether the name in an RFB handshake is this panel's.
    ///
    /// The legacy server converts the name to one byte per character in its Windows code page, so
    /// "Yuval's iPhone" with a curly apostrophe comes back changed there: only ASCII characters can be
    /// compared. The Store sends "HomeTouch" for every panel until yuvalrakavy/Store#683 is done.
    func matches(handshakeName: Data) -> Bool {
        if handshakeName == Data(name.utf8) || handshakeName == Data("HomeTouch".utf8) { return true }
        let expected = Array(name.utf16)
        guard expected.count == handshakeName.count, expected.contains(where: { $0 < 0x80 }) else { return false }
        return zip(expected, handshakeName).allSatisfy { $0 >= 0x80 || $0 == UInt16($1) }
    }
}

public struct HostPort: Sendable, Equatable, Codable {
    public var host: String
    public var port: UInt16
    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }
}

/// The name/value list used by discovery, in both directions.
enum Properties {
    static func pack(_ pairs: [(String, String)]) -> Data {
        var out = Data()
        for (name, value) in pairs {
            for text in [name, value] {
                // A length is 16 bits. Nothing sent here comes near it.
                let bytes = Data(text.utf8.prefix(Int(UInt16.max)))
                out.put(UInt16(bytes.count))
                out.append(bytes)
            }
        }
        out.put(UInt16(0))
        return out
    }

    /// Stops quietly at the first incomplete pair: this parses whatever arrives from the network.
    static func unpack(_ data: Data) -> [String: String] {
        var buffer = ByteBuffer(data)
        var result: [String: String] = [:]
        func text(_ buffer: inout ByteBuffer) -> Data? {
            guard buffer.count >= 2 else { return nil }
            let length = Int(buffer.u16())
            return buffer.count >= length ? buffer.data(length) : nil
        }
        while let name = text(&buffer), !name.isEmpty, let value = text(&buffer) {
            if let n = String(data: name, encoding: .utf8), let v = String(data: value, encoding: .utf8) {
                result[n] = v
            }
        }
        return result
    }

    static func serverAddress(in reply: Data) -> HostPort? {
        let fields = unpack(reply)
        guard let host = fields["Server"], !host.isEmpty,
              let port = fields["Port"].flatMap({ UInt16($0) }), port > 0 else { return nil }
        return HostPort(host: host, port: port)
    }
}
