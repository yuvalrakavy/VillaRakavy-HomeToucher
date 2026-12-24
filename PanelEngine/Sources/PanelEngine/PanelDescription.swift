import CryptoKit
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
    /// Whether this device plays the sounds of its panel. A server takes silence for no.
    var canPlaySound = false

    public init(name: String, width: Int, height: Int, formFactor: String, device: String) {
        self.name = name
        self.width = width
        self.height = height
        self.formFactor = formFactor
        self.device = device
    }

    /// Both servers draw for a size, so only another size needs a new connection.
    func sameSize(as other: PanelDescription) -> Bool { width == other.width && height == other.height }

    /// The discovery query for a server.
    ///
    /// `Digest` stands for everything a server must agree on. A server that knows it returns it in front of
    /// the panel's name, so that a saved port can be checked without asking again. The server's own name is
    /// part of it, because two houses may use the same addresses.
    func query(for zone: String) -> Data {
        let digest = SHA256.hash(data: Properties.pack([("Domain", zone)] + fields))
        return Properties.pack(fields + [("Digest", digest.prefix(6).map { String(format: "%02x", $0) }.joined())])
    }

    private var fields: [(String, String)] {
        [
            ("Name", name),
            ("ScreenWidth", String(width)), ("ScreenHeight", String(height)),
            ("FormFactor", formFactor), ("Device", device), ("Application", "HomeTouch"),
            ("SafeTop", String(safeTop)), ("SafeBottom", String(safeBottom)),
            ("SafeLeft", String(safeLeft)), ("SafeRight", String(safeRight)),
        ] + (canPlaySound ? [("CanPlaySound", "true")] : [])
    }
}

/// What a server says about a panel in the RFB handshake.
///
/// A new server puts the query's digest before the name, and the legacy server converts the
/// name to its Windows code page. So the name is never read, only compared with an earlier one.
public struct ServedPanel: Sendable, Equatable, Codable {
    public var name: Data
    public var width: Int
    public var height: Int

    public init(name: Data, width: Int, height: Int) {
        self.name = name
        self.width = width
        self.height = height
    }

    /// The Store sends "HomeTouch" for every panel until yuvalrakavy/Store#683 is done.
    var identifiesPanel: Bool { name != Data("HomeTouch".utf8) }
}

public struct HostPort: Sendable, Equatable, Codable {
    public var host: String
    public var port: UInt16
    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    /// An address typed by hand: an IPv4 address or a host name, with a port if it is not 5900.
    public init?(typed text: String) {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        guard (1...2).contains(parts.count), !parts[0].isEmpty, parts[0].unicodeScalars.allSatisfy(allowed.contains),
              let port = parts.count == 2 ? UInt16(parts[1]) : 5900, port > 0 else { return nil }
        self.init(host: String(parts[0]), port: port)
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
