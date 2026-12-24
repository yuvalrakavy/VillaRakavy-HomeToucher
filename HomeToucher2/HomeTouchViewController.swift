//
//  HomeTouchViewController.swift
//  HomeToucher2
//
//  Created by Yuval Rakavy on 13.10.2015.
//  Copyright © 2015 Yuval Rakavy. All rights reserved.
//

import CoreLocation
import PanelEngine
import UIKit

@MainActor
class HomeTouchViewController: UIViewController {

    @IBOutlet var frameBufferView: FrameBufferView!
    @IBOutlet weak var stateLabel: UILabel!

    let model = HomeTouchModel()
    let cache: FrameCache

    /// What the running connection was started with.
    private struct Choice: Equatable {
        var target: PanelTarget
        var caching: Bool
    }

    private var current: Choice?
    private var client: PanelClient?
    private var connection: Task<Void, Never>?
    private var isOnScreen = false
    private var isInBackground = false

    private var stateLabelTimer: Task<Void, any Error>?
    private weak var zoneSelectionController: HomeTouchZoneSelectionViewController?

    private let locationManager = CLLocationManager()
    /// The zone the device was last seen in, so that a zone is selected on arrival and not again while staying.
    private var zoneHere: String?

    #if BL_BEACON
    var beacon: Beacon?
    #endif

    required init?(coder: NSCoder) {
        let caches = URL.cachesDirectory
        // Two files that versions up to 3.5 never deleted.
        for name in ["FrameUpdates.keys", "FrameUpdates.data"] {
            try? FileManager.default.removeItem(at: caches.appending(path: name))
        }
        cache = FrameCache(folder: caches.appending(path: "Frames"))
        super.init(coder: coder)
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        #if BL_BEACON
        self.beacon = Beacon(uuid: model.beaconUUID)
        if model.beaconState {
            self.beacon?.activate(info: model.beaconInfo)
        }
        #endif

        stateLabel.isHidden = true
        frameBufferView.onLayout = { [weak self] in self?.layoutChanged() }
        frameBufferView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        frameBufferView.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(pressed)))

        locationManager.delegate = self
        locationManager.desiredAccuracy = 100               // 100m accuracy is good enough
        locationManager.distanceFilter = 50                 // Deliver a new location when the device moved by 50m
        updateLocationUse()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isOnScreen = true
        becomeFirstResponder()                              // receives the shake
        refresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isOnScreen = false
        disconnect()
    }

    // MARK: Connection

    func enteredBackground() {
        isInBackground = true
        disconnect()
    }

    func willEnterForeground() {
        isInBackground = false
        refresh()
    }

    /// Makes the connection match the settings. Does nothing when it already does.
    func refresh() {
        guard isOnScreen, !isInBackground else { return }
        guard let target = model.target else {
            disconnect()
            showZoneSelector()
            return
        }
        let wanted = Choice(target: target, caching: !model.DisableCaching)
        guard wanted != current else { return }

        let previous = connection
        previous?.cancel()
        current = wanted
        let client = PanelClient(panel: frameBufferView.panel, zones: BonjourZones(), memory: model.zones,
                                 cache: wanted.caching ? cache : nil)
        self.client = client
        connection = Task { [weak self] in
            await previous?.value                           // its last events must not mix with the new ones
            await client.run(target) { [weak self] event in await self?.handle(event) }
        }
    }

    private func disconnect() {
        connection?.cancel()
        client = nil
        current = nil
        hideStateLabel()
    }

    private func handle(_ event: PanelEvent) {
        switch event {
        case .connecting(let problem):
            if let problem { NSLog("Panel connection failed: \(problem)") }
            guard current != nil else { return }
            showStateLabel(NSLocalizedString("LookingForHomeTouchServer", comment: ""))
        case .connected(let size):
            NSLog("Connected, panel size \(size)")
            hideStateLabel()
        case .image(let image, _):
            frameBufferView.show(image)
        case .api(let call):
            NSLog("API call from the server: \(call["Method"] ?? "no method")")
        }
    }

    private func layoutChanged() {
        guard let client else { return }
        let panel = frameBufferView.panel
        guard panel.width > 0, panel.height > 0 else { return }
        Task { await client.update(panel) }
    }

    /// Shows the label after two seconds, so that an ordinary connection shows nothing.
    private func showStateLabel(_ text: String) {
        stateLabel.text = text
        guard stateLabelTimer == nil else { return }
        stateLabelTimer = Task { [weak self] in
            try await Task.sleep(for: .seconds(2))
            self?.stateLabel.isHidden = false
        }
    }

    private func hideStateLabel() {
        stateLabelTimer?.cancel()
        stateLabelTimer = nil
        stateLabel.isHidden = true
    }

    // MARK: Touch

    private var lastPressed: (x: Int, y: Int)?

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard let (x, y) = frameBufferView.pixel(under: recognizer) else { return }
        client?.pointer(down: true, x: x, y: y)
        client?.pointer(down: false, x: x, y: y)
    }

    @objc private func pressed(_ recognizer: UILongPressGestureRecognizer) {
        let pixel = frameBufferView.pixel(under: recognizer)
        switch recognizer.state {
        case .began:
            guard let pixel else { return }
            lastPressed = pixel
            client?.pointer(down: true, x: pixel.x, y: pixel.y)
        case .changed:
            // Movement is not sent, as in every earlier version. The finger may slide off the picture.
            if let pixel, lastPressed != nil { lastPressed = pixel }
        case .ended, .cancelled, .failed:
            guard let last = lastPressed else { return }
            lastPressed = nil
            let (x, y) = pixel ?? last
            client?.pointer(down: false, x: x, y: y)
        default:
            break
        }
    }

    // MARK: Zone selection

    override var canBecomeFirstResponder: Bool { true }

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        if motion == .motionShake { showZoneSelector() }
    }

    private func showZoneSelector() {
        guard presentedViewController == nil else { return }
        performSegue(withIdentifier: "showZoneSelector", sender: nil)
    }

    override func prepare(for segue: UIStoryboardSegue, sender: Any?) {
        if let selector = segue.destination as? HomeTouchZoneSelectionViewController {
            zoneSelectionController = selector
            selector.controller = self
        }
    }

    /// Selects a zone, chosen from the list, by a Home screen quick action, by URL or by location.
    func select(zone name: String) {
        model.zones.add(name)
        model.homeTouchManagerServiceName = name
        model.defineShortcuts()
        refresh()
    }

    /// The zone selector was closed, by a button or by a swipe.
    func zoneSelectorClosed() {
        guard isOnScreen else { return }
        becomeFirstResponder()
        refresh()
    }

    // MARK: Location

    var isLocationAllowed: Bool {
        switch locationManager.authorizationStatus {
        case .denied, .restricted: false
        default: true
        }
    }

    var isGeoSelectEnabled: Bool { isLocationAllowed && model.geoSelectEnabled }

    func setGeoSelect(_ enabled: Bool) {
        model.geoSelectEnabled = enabled && isLocationAllowed
        if model.geoSelectEnabled, locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
        updateLocationUse()
    }

    /// The location is read only while the user wants zones selected by it.
    private func updateLocationUse() {
        if isGeoSelectEnabled {
            locationManager.startUpdatingLocation()
        } else {
            locationManager.stopUpdatingLocation()
            zoneHere = nil
        }
    }
}

extension HomeTouchViewController: @MainActor CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        updateLocationUse()
        zoneSelectionController?.redisplay()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isGeoSelectEnabled, let here = locations.last else { return }
        let nearest = model.zones.locations
            .map { (name: $0.key, distance: $0.value.distance(from: here)) }
            .filter { $0.distance < 500 }
            .min { $0.distance < $1.distance }
        guard nearest?.name != zoneHere else { return }
        zoneHere = nearest?.name
        if let name = nearest?.name { select(zone: name) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: any Error) {
        NSLog("Location failed with \(error)")
    }
}
