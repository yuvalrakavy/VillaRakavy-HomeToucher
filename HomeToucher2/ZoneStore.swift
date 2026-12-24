//
//  ZoneStore.swift
//  HomeToucher2
//

import CoreLocation
import Foundation
import PanelEngine
import Synchronization

/// The zones this device knows, kept in the user defaults.
///
/// A zone is added when the user chooses it and stays until the user removes it. The engine only updates it,
/// so a connection that is still closing cannot bring a removed zone back.
final class ZoneStore: ZoneMemory {
    private static let key = "Zones"

    private let zones: Mutex<[String: SavedZone]>

    init() {
        let store = UserDefaults.standard
        if let data = store.data(forKey: Self.key), let saved = try? JSONDecoder().decode([String: SavedZone].self, from: data) {
            zones = Mutex(saved)
        } else {
            zones = Mutex(Self.fromVersion3(store))
        }
    }

    var names: [String] { zones.withLock { $0.keys.sorted() } }

    var tests: Set<String> { zones.withLock { Set($0.filter { $0.value.isTest == true }.keys) } }

    var locations: [String: CLLocation] {
        zones.withLock { zones in
            zones.compactMapValues { zone in
                guard let latitude = zone.latitude, let longitude = zone.longitude else { return nil }
                return CLLocation(latitude: latitude, longitude: longitude)
            }
        }
    }

    func add(_ name: String) {
        change { if $0[name] == nil { $0[name] = SavedZone() } }
    }

    func remove(_ name: String) {
        change { $0[name] = nil }
    }

    /// Takes over what the servers on this network announce, for the zones that are already here.
    func learn(_ found: [Zone]) {
        change { zones in
            for zone in found { zones[zone.name]?.learn(zone) }
        }
    }

    // MARK: ZoneMemory

    func load(_ zone: String) -> SavedZone? { zones.withLock { $0[zone] } }

    func save(_ saved: SavedZone, for zone: String) {
        change { if $0[zone] != nil { $0[zone] = saved } }
    }

    private func change(_ body: (inout [String: SavedZone]) -> Void) {
        zones.withLock { zones in
            let before = zones
            body(&zones)
            guard zones != before, let data = try? JSONEncoder().encode(zones) else { return }
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    /// Versions up to 3.5 kept each zone's address as a `sockaddr_in`, and its location in two more dictionaries.
    private static func fromVersion3(_ store: UserDefaults) -> [String: SavedZone] {
        let addresses = store.dictionary(forKey: "HomeTouchManagers") as? [String: Data] ?? [:]
        let latitudes = store.dictionary(forKey: "HomeTouchManagerLatitudes") as? [String: Double] ?? [:]
        let longitudes = store.dictionary(forKey: "HomeTouchManagerlongitudes") as? [String: Double] ?? [:]
        var zones: [String: SavedZone] = [:]
        for (name, address) in addresses {
            zones[name] = SavedZone(manager: hostPort(address), latitude: latitudes[name], longitude: longitudes[name])
        }
        return zones
    }

    private static func hostPort(_ address: Data) -> HostPort? {
        let bytes = [UInt8](address)
        guard bytes.count >= 8, bytes[1] == UInt8(AF_INET) else { return nil }
        return HostPort(host: bytes[4..<8].map(String.init).joined(separator: "."),
                        port: UInt16(bytes[2]) << 8 | UInt16(bytes[3]))
    }
}
