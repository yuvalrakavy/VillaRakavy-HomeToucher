//
//  AppSettings.swift
//  HomeToucher2
//

import Observation
import PanelEngine
import UIKit

/// What the user chose, kept in the user defaults. The keys of versions up to 3.5 are still used.
@MainActor @Observable
final class AppSettings {
    /// The house to connect to, by the name its server announces.
    var zone: String? { didSet { store.set(zone, forKey: "HomeTouchManagerServiceName") } }
    var selectsByLocation: Bool { didSet { store.set(selectsByLocation, forKey: "GeoSelectEnabled") } }
    var savesPictures: Bool { didSet { store.set(!savesPictures, forKey: "DisableCaching") } }

    /// Connect to a panel's port entered by hand, not to a zone.
    var usesAddress: Bool { didSet { store.set(usesAddress, forKey: "UseSpecificServer") } }
    var address: String { didSet { store.set(address, forKey: "SpecificServerAddress") } }

    /// Empty for the device's own name.
    var panelName: String { didSet { store.set(panelName, forKey: "PanelName") } }
    var vibrates: Bool { didSet { store.set(vibrates, forKey: "Vibrates") } }
    var staysOnWhileCharging: Bool { didSet { store.set(staysOnWhileCharging, forKey: "StaysOnWhileCharging") } }

    @ObservationIgnored private let store = UserDefaults.standard

    init() {
        zone = store.string(forKey: "HomeTouchManagerServiceName")
        selectsByLocation = store.bool(forKey: "GeoSelectEnabled")
        savesPictures = !store.bool(forKey: "DisableCaching")
        usesAddress = store.bool(forKey: "UseSpecificServer")
        address = store.string(forKey: "SpecificServerAddress") ?? ""
        panelName = store.string(forKey: "PanelName") ?? ""
        vibrates = store.object(forKey: "Vibrates") as? Bool ?? true
        staysOnWhileCharging = store.bool(forKey: "StaysOnWhileCharging")
    }

    /// What to connect to. Nil when no zone was chosen, or when the typed address is unusable.
    var target: PanelTarget? {
        usesAddress ? HostPort(typed: address).map { .direct($0) } : zone.map { .zone($0) }
    }

    /// The name by which servers know this panel.
    var nameForServers: String {
        let name = panelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? UIDevice.current.name : name
    }
}
