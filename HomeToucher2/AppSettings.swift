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
    var cachesImages: Bool { didSet { store.set(!cachesImages, forKey: "DisableCaching") } }

    /// Empty for the device's own name.
    var panelName: String { didSet { store.set(panelName, forKey: "PanelName") } }
    var vibrates: Bool { didSet { store.set(vibrates, forKey: "Vibrates") } }
    var staysOnWhileCharging: Bool { didSet { store.set(staysOnWhileCharging, forKey: "StaysOnWhileCharging") } }

    @ObservationIgnored private let store = UserDefaults.standard

    init() {
        zone = store.string(forKey: "HomeTouchManagerServiceName")
        selectsByLocation = store.bool(forKey: "GeoSelectEnabled")
        cachesImages = !store.bool(forKey: "DisableCaching")
        panelName = store.string(forKey: "PanelName") ?? ""
        vibrates = store.object(forKey: "Vibrates") as? Bool ?? true
        staysOnWhileCharging = store.bool(forKey: "StaysOnWhileCharging")
    }

    /// The name by which servers know this panel.
    var nameForServers: String {
        let name = panelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? UIDevice.current.name : name
    }
}
