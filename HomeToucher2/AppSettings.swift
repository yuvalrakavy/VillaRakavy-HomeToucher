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
    var showsTestHomes: Bool { didSet { store.set(showsTestHomes, forKey: "ShowsTestHomes") } }
    var cachesImages: Bool { didSet { store.set(!cachesImages, forKey: "DisableCaching") } }

    /// Empty for the device's own name.
    var panelName: String { didSet { store.set(panelName, forKey: "PanelName") } }
    var vibrates: Bool { didSet { store.set(vibrates, forKey: "Vibrates") } }
    var staysOnWhileCharging: Bool { didSet { store.set(staysOnWhileCharging, forKey: "StaysOnWhileCharging") } }

    @ObservationIgnored private let store = UserDefaults.standard

    init() {
        zone = store.string(forKey: "HomeTouchManagerServiceName")
        selectsByLocation = store.bool(forKey: "GeoSelectEnabled")
        showsTestHomes = store.bool(forKey: "ShowsTestHomes")
        cachesImages = !store.bool(forKey: "DisableCaching")
        panelName = store.string(forKey: "PanelName") ?? ""
        vibrates = store.object(forKey: "Vibrates") as? Bool ?? true
        staysOnWhileCharging = store.bool(forKey: "StaysOnWhileCharging")
    }

    /// The user has seen, or needed no telling, how to open the bar.
    var knowsBar: Bool {
        get { store.bool(forKey: "KnowsBar") }
        set { store.set(newValue, forKey: "KnowsBar") }
    }

    /// The largest size this device was seen with. A backup may be restored to another model, and an iPad may
    /// show the app on another screen, so each has its own.
    func panelSize(on screen: String) -> PanelSize? {
        store.data(forKey: Self.sizeKey(screen)).flatMap { try? JSONDecoder().decode(PanelSize.self, from: $0) }
    }

    func remember(_ size: PanelSize, on screen: String) {
        store.set(try? JSONEncoder().encode(size), forKey: Self.sizeKey(screen))
    }

    private static func sizeKey(_ screen: String) -> String { "PanelSize " + screen }

    /// iOS tells apps only "iPhone" or "iPad", and two devices with one name would share a panel. So a new
    /// device needs a name before its first home.
    var needsPanelName: Bool { zone == nil && hasNoName }

    /// A device that comes from version 3.5 has a home already. It is asked once, and may keep what it had.
    var offersPanelName: Bool { zone != nil && hasNoName && !store.bool(forKey: "KeepsDeviceName") }

    func keepDeviceName() { store.set(true, forKey: "KeepsDeviceName") }

    private var hasNoName: Bool { panelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The name by which servers know this panel.
    var nameForServers: String {
        let name = panelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? UIDevice.current.name : name
    }
}
