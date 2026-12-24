//
//  HomeTouchModel.swift
//  HomeToucher2
//
//  Created by Yuval Rakavy on 12.10.2015.
//  Copyright © 2015 Yuval Rakavy. All rights reserved.
//

import Foundation
import UIKit
import PanelEngine

let ServiceNameKey = "HomeTouchManagerServiceName"
let geoSelectEnabledKey = "GeoSelectEnabled"
let beaconStateKey = "BeaconState"
let beaconMajorKey = "BeaconMajor"
let beaconMinorKey = "BeaconMinor"
let disableCachingKey = "DisableCaching"
let useSpecificServerKey = "UseSpecificServer"
let specificServerAddressKey = "SpecificServerAddress"

public typealias iBeaconInfo = (major: UInt16, minor: UInt16)

@MainActor
class HomeTouchModel {
    public var homeTouchManagerServiceName: String? {
        willSet(serviceName) {
            if serviceName != homeTouchManagerServiceName {
                let store = UserDefaults();
                
                store.setValue(serviceName, forKey: ServiceNameKey);
                store.synchronize()
            }
        }
    }
    
    private var _geoSelectEnabled: Bool?
    
    public var geoSelectEnabled: Bool {
        get {
            if let result = self._geoSelectEnabled {
                return result
            }
            else {
                self._geoSelectEnabled = UserDefaults().bool(forKey: geoSelectEnabledKey)
                return self._geoSelectEnabled ?? false
            }
        }

        set {
            if newValue != self._geoSelectEnabled {
                let store = UserDefaults()
                
                self._geoSelectEnabled = newValue
                store.setValue(newValue, forKey: geoSelectEnabledKey)
                store.synchronize()
            }
        }
    }

    private var _disableCaching: Bool?
    
    public var DisableCaching: Bool {
        get {
            if let result = self._disableCaching {
                return result
            }
            else {
                self._disableCaching = UserDefaults().bool(forKey: disableCachingKey)
                return self._disableCaching ?? false
            }
        }
        
        set {
            if newValue != self._disableCaching {
                let store = UserDefaults()
                
                self._disableCaching = newValue
                store.setValue(newValue, forKey: disableCachingKey)
                store.synchronize()
            }
        }
    }
    
    /// The zones this device knows.
    let zones = ZoneStore()

    /// What to connect to. Nil when no zone was chosen, or when the address entered by hand is unusable.
    var target: PanelTarget? {
        guard useSpecificServer else { return homeTouchManagerServiceName.map { .zone($0) } }
        let host = (specificServerName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // An IPv4 address or a host name. Anything else can never connect.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        guard !host.isEmpty, host.unicodeScalars.allSatisfy(allowed.contains),
              let port = UInt16(exactly: specificServerPort), port > 0 else { return nil }
        return .direct(HostPort(host: host, port: port))
    }

    private var _useSpecificServer: Bool?
    
    public var useSpecificServer: Bool {
        get {
            if let r = _useSpecificServer {
                return r
            }
            else {
                self._useSpecificServer = UserDefaults().bool(forKey: useSpecificServerKey)
                return self._useSpecificServer ?? false
            }
        }
        
        set {
            if newValue != self._useSpecificServer {
                let store = UserDefaults()
                
                self._useSpecificServer = newValue
                store.setValue(newValue, forKey: useSpecificServerKey)
                store.synchronize()
            }
        }
    }
    
    private var _specificServerAddress : String?
    
    public var specificServerAddress : String? {
        get {
            if(_specificServerAddress == nil) {
                self._specificServerAddress = UserDefaults().string(forKey: specificServerAddressKey)
            }
            return self._specificServerAddress
        }
        
        set {
            if newValue != self._specificServerAddress {
                let store = UserDefaults()
                
                self._specificServerAddress = newValue
                
                if let v = newValue {
                    store.setValue(v, forKey: specificServerAddressKey)
                }
                else {
                    store.removeObject(forKey: specificServerAddressKey)
                }
                
                store.synchronize()
            }
        }
    }
    
    public var specificServerName: String? {
        get {
            if let a = self.specificServerAddress {
                let columnIndex = a.firstIndex(of: ":") ?? a.endIndex
                
                return String(a[..<columnIndex])
            }
            else {
                return nil
            }
        }
    }
    
    public var specificServerPort: Int {
        get {
            if let a = self.specificServerAddress, let columnIndex = a.firstIndex(of: ":") {
                return Int(a[a.index(columnIndex, offsetBy: 1) ..< a.endIndex]) ?? 5900
            }
            else {
                return 5900             // Default port
            }
        }
    }
    
    init() {
        homeTouchManagerServiceName = UserDefaults.standard.string(forKey: ServiceNameKey)
        self.defineShortcuts()
    }

    private var _beaconState: Bool?
    private var _beaconInfo: iBeaconInfo?
    
    private func loadBeaconInfo<R>(_ result: () -> R) -> R {
        let store = UserDefaults()
        
        self._beaconState = store.bool(forKey: beaconStateKey)
        self._beaconInfo = (UInt16(store.integer(forKey: beaconMajorKey)), UInt16(store.integer(forKey: beaconMinorKey)))
        return result()
    }
    
    private func storeBeaconInfo(_ value: Any, forKey: String) {
        let store = UserDefaults()
        store.setValue(value, forKey: beaconStateKey)
        store.synchronize()
    }
    
    public let beaconUUID = UUID(uuidString:"D81B3C4A-5D8B-42FD-9EAA-86341A5590D4")!
    
    public var beaconState: Bool {
        get { return self._beaconState ?? self.loadBeaconInfo { () in self._beaconState! } }
        
        set {	
            self._beaconState = newValue
            self.storeBeaconInfo(newValue, forKey: beaconStateKey)
        }
    }
 
    public var beaconInfo: iBeaconInfo {
        get { return self._beaconInfo ?? self.loadBeaconInfo { () in self._beaconInfo! } }
        
        set {
            self._beaconInfo = newValue
            
            let store = UserDefaults()
            store.setValue(newValue.major, forKey: beaconMajorKey)
            store.setValue(newValue.minor, forKey: beaconMinorKey)
            store.synchronize()
        }
    }
    
    func remove(zone name: String) {
        zones.remove(name)
        if name == homeTouchManagerServiceName { homeTouchManagerServiceName = nil }
        defineShortcuts()
    }

    public func defineShortcuts() {
        if UIApplication.shared.shortcutItems != nil {
            var shortcuts : [UIApplicationShortcutItem] = []
            
            for name in zones.names {
                shortcuts.append(UIApplicationShortcutItem(type: "HomeTouchManager", localizedTitle: name))
            }
            
            UIApplication.shared.shortcutItems = shortcuts
        }
    }
}
