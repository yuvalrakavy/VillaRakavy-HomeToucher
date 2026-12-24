//
//  LocationWatcher.swift
//  HomeToucher2
//

import CoreLocation

/// Tells when the device arrives at a known house. The location is read only while `isOn`.
@MainActor
final class LocationWatcher: NSObject, @MainActor CLLocationManagerDelegate {
    var places: () -> [String: CLLocation] = { [:] }
    /// Called on arrival, and not again while staying.
    var onArrival: (String) -> Void = { _ in }

    var isOn = false { didSet { if isOn != oldValue { update() } } }

    private let manager = CLLocationManager()
    private var placeHere: String?

    override init() {
        super.init()
        manager.desiredAccuracy = 100
        manager.distanceFilter = 50
        manager.delegate = self
    }

    private func update() {
        guard isOn else {
            manager.stopUpdatingLocation()
            placeHere = nil
            return
        }
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if isOn { update() }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isOn, let here = locations.last else { return }
        let nearest = places()
            .map { (name: $0.key, distance: $0.value.distance(from: here)) }
            .filter { $0.distance < 500 }
            .min { $0.distance < $1.distance }
        guard nearest?.name != placeHere else { return }
        placeHere = nearest?.name
        if let name = nearest?.name { onArrival(name) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        NSLog("Location failed with \(error)")
    }
}
