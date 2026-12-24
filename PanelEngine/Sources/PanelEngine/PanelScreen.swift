import CoreGraphics
import Foundation

/// What is on the panel's screen, as the server describes it for assistive technology and tests.
public struct PanelScreen: Sendable, Equatable {
    public struct Item: Sendable, Equatable {
        public enum Kind: String, Sendable { case text, button, slider, image }

        /// Stays while the item stays, and is never used again for another one.
        public var id: String
        public var kind: Kind
        /// In panel pixels.
        public var frame: CGRect
        /// Where a finger reaches it, when that is not its middle.
        public var point: CGPoint?
        public var label: String?
        public var value: String?
        /// Nil for something that cannot be on or off.
        public var isOn: Bool?
        public var isEnabled = true
        public var actions: Set<PanelAction> = []
        /// The name in the panel's script, for tests.
        public var name: String?
    }

    /// Changes when another screen or window comes to the front.
    public var id: String
    public var title: String?
    /// The language of the texts, such as "he".
    public var language: String?
    /// In reading order.
    public var items: [Item]
}

/// What can be done with an item.
public enum PanelAction: String, Sendable {
    case press, hold, raise, lower
}

extension PanelScreen: Decodable {
    private enum CodingKeys: String, CodingKey { case id = "screen", title, language, items }

    /// Nil when the list cannot be read.
    init?(json: String) {
        guard let screen = try? JSONDecoder().decode(Self.self, from: Data(json.utf8)) else { return nil }
        self = screen
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        language = try values.decodeIfPresent(String.self, forKey: .language)
        var known: Set<String> = []
        items = try values.decode([Readable].self, forKey: .items).compactMap(\.item).filter { known.insert($0.id).inserted }
    }

    /// An item of a kind that a later server may add is left out, and the others are still used.
    private struct Readable: Decodable {
        let item: Item?
        init(from decoder: any Decoder) { item = try? Item(from: decoder) }
    }
}

extension PanelScreen.Item: Decodable {
    private enum CodingKeys: String, CodingKey {
        case id, kind, frame = "rect", point, label, value, isOn = "on", isEnabled = "enabled", actions, name
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        guard let kind = Kind(rawValue: try values.decode(String.self, forKey: .kind)) else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: values, debugDescription: "unknown kind")
        }
        self.kind = kind
        let sides = try values.decode([Double].self, forKey: .frame)
        guard sides.count == 4, sides.allSatisfy({ abs($0) < 100_000 }) else {
            throw DecodingError.dataCorruptedError(forKey: .frame, in: values, debugDescription: "not four usable numbers")
        }
        frame = CGRect(x: sides[0], y: sides[1], width: sides[2], height: sides[3])
        if let point = try values.decodeIfPresent([Double].self, forKey: .point), point.count == 2,
           point.allSatisfy({ abs($0) < 100_000 }) {
            self.point = CGPoint(x: point[0], y: point[1])
        }
        label = try values.decodeIfPresent(String.self, forKey: .label)
        value = try values.decodeIfPresent(String.self, forKey: .value)
        isOn = try values.decodeIfPresent(Bool.self, forKey: .isOn)
        isEnabled = try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        actions = Set((try values.decodeIfPresent([String].self, forKey: .actions) ?? []).compactMap(PanelAction.init))
        name = try values.decodeIfPresent(String.self, forKey: .name)
    }
}
