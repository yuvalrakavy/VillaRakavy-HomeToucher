//
//  PanelModel.swift
//  HomeToucher2
//

import Observation
import PanelEngine
import UIKit

/// Keeps the panel on screen connected to what the settings say.
@MainActor @Observable
final class PanelModel {
    let settings = AppSettings()
    let cache: FrameCache

    /// The zones this device knows, sorted, and which of them are for tests.
    private(set) var zoneNames: [String]
    private var testZones: Set<String>
    /// The zones on this network.
    private var found: [Zone] = []
    /// The picture on screen is live and takes touches.
    private(set) var isConnected = false
    /// There has been no connection for so long that the user should be told.
    private(set) var showsNoConnection = false
    var showsSettings = false
    /// A device from version 3.5 is being asked for a name of its own.
    var asksForName = false
    /// The size this device asks for. Its picture may be shown smaller.
    private(set) var panelSize: PanelSize?
    /// The bar for switching homes and opening the settings.
    private(set) var showsBar = false
    /// The user is being told how to open the bar.
    private(set) var showsHint = false

    /// What the running connection was started with.
    private struct Choice: Equatable {
        var zone: String
        var caching: Bool
        var name: String
    }

    @ObservationIgnored private let zones = ZoneStore()
    @ObservationIgnored private let location = LocationWatcher()
    @ObservationIgnored private let sound = SoundPlayer()
    @ObservationIgnored private weak var view: FrameBufferView?
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var current: Choice?
    @ObservationIgnored private var client: PanelClient?
    @ObservationIgnored private var connection: Task<Void, Never>?
    @ObservationIgnored private var patience: Task<Void, any Error>?
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var sizing: Task<Void, any Error>?
    @ObservationIgnored private let vibration = UIImpactFeedbackGenerator(style: .light)

    init() {
        let caches = URL.cachesDirectory
        // Two files that versions up to 3.5 never deleted.
        for name in ["FrameUpdates.keys", "FrameUpdates.data"] {
            try? FileManager.default.removeItem(at: caches.appending(path: name))
        }
        cache = FrameCache(folder: caches.appending(path: "Frames"))
        // Versions up to 3.5 kept the chosen home apart from the known ones.
        if let zone = settings.zone { zones.add(zone) }
        zoneNames = zones.names
        testZones = zones.tests

        location.places = { [weak self, zones] in
            zones.locations.filter { self?.isOffered($0.key) ?? false }
        }
        location.onArrival = { [weak self] name in self?.select(zone: name) }
        location.isOn = settings.selectsByLocation

        UIDevice.current.isBatteryMonitoringEnabled = true
        NotificationCenter.default.addObserver(forName: UIDevice.batteryStateDidChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateScreenLock() }
        }
        updateScreenLock()
        updateQuickActions()
    }

    func attach(_ view: FrameBufferView) {
        self.view = view
        view.onLayout = { [weak self] in self?.layoutChanged() }
        view.onTouch = { [weak self] down, x, y in self?.touch(down: down, x: x, y: y) }
        view.onAction = { [weak self] action, item in
            guard let self, isConnected, !showsBar, !showsSettings, !asksForName else { return nil }
            return client?.act(action, on: item)
        }
        view.onReading = { [weak self] in self?.client?.reportReading() }
        view.onHold = { [weak self] in self?.openBar() }
    }

    // MARK: Connection

    func becameActive() {
        isActive = true
        if search == nil { search = Task { [weak self] in await self?.lookForHomes() } }
        if settings.offersPanelName, !showsSettings { asksForName = true }
        refresh()
    }

    func enteredBackground() {
        isActive = false
        showsBar = false
        showsHint = false
        search?.cancel()
        search = nil
        sizing?.cancel()
        disconnect()
    }

    /// Makes the connection match the settings. Does nothing when it already does.
    func refresh() {
        guard isActive, let view else { return }
        guard let zone = settings.zone else {
            disconnect()
            view.clear()
            showsSettings = true
            return
        }
        let wanted = Choice(zone: zone, caching: settings.cachesImages, name: settings.nameForServers)
        guard wanted != current else { return }

        let previous = connection
        previous?.cancel()
        // The last picture of another house would be misleading.
        if let current, current.zone != zone { view.clear() }

        view.panelName = wanted.name
        // Before the first layout there is no size to ask for. `layoutChanged` comes back here.
        guard let panel = panelToAsk(view) else {
            // Meanwhile touches must not go on to the home that was left.
            disconnect()
            return
        }
        current = wanted
        let client = PanelClient(panel: panel, zones: BonjourZones(), memory: zones,
                                 cache: wanted.caching ? cache : nil, sound: sound)
        self.client = client
        waitForPicture()
        connection = Task { [weak self] in
            await previous?.value                           // its last events must not mix with the new ones
            await client.run(zone) { [weak self] event in await self?.handle(event, from: client) }
        }
    }

    /// Starts again at once, without waiting for the next attempt.
    func tryNow() {
        current = nil
        refresh()
    }

    private func disconnect() {
        connection?.cancel()
        client = nil
        current = nil
        isConnected = false
        patience?.cancel()
        patience = nil
        showsNoConnection = false
        view?.describe(nil)
    }

    private func handle(_ event: PanelEvent, from sender: PanelClient) {
        guard sender === client else { return }
        switch event {
        case .connecting(let problem):
            if let problem { NSLog("Panel connection failed: \(problem)") }
            waitForPicture()
        case .connected(let size):
            NSLog("Connected, panel size \(size)")
        case .image(let image, _):
            view?.show(image)
            isConnected = true
            explainBar()
            patience?.cancel()
            patience = nil
            showsNoConnection = false
        case .screen(let screen):
            view?.describe(screen)
        case .actionResult(let request, let refusal):
            guard let refusal else { return }
            NSLog("The server refused action \(request): \(refusal)")
            view?.actionRefused(request)
            UIAccessibility.post(notification: .announcement, argument: String(localized: "Not available now"))
        case .api(let call):
            NSLog("API call from the server: \(call["Method"] ?? "no method")")
        }
    }

    /// An ordinary connection takes less than two seconds and shows no message.
    private func waitForPicture() {
        isConnected = false
        view?.describe(nil)
        guard patience == nil else { return }
        patience = Task { [weak self] in
            try await Task.sleep(for: .seconds(2))
            self?.showsNoConnection = true
        }
    }

    private func layoutChanged() {
        // In the background iOS tries other sizes, for the pictures in the app switcher.
        guard isActive, let view, let panel = panelToAsk(view) else { return }
        Task {
            if let client { await client.update(panel) } else { refresh() }
        }
        // While a window opens, turns or is dragged it passes through sizes that must not be kept.
        sizing?.cancel()
        sizing = Task { [weak self] in
            try await Task.sleep(for: .seconds(1))
            self?.rememberSize()
        }
    }

    private func rememberSize() {
        guard isActive, let view, let screen = view.screenName else { return }
        let known = settings.panelSize(on: screen)
        if let size = PanelSize.remembered(after: view.area, known: known), size != known {
            settings.remember(size, on: screen)
        }
    }

    private func panelToAsk(_ view: FrameBufferView) -> PanelDescription? {
        guard let screen = view.screenName,
              let size = PanelSize.wanted(in: view.area, known: settings.panelSize(on: screen)) else { return nil }
        if size != panelSize { panelSize = size }
        return view.panel(size)
    }

    private func touch(down: Bool, x: Int, y: Int) {
        guard isConnected else { return }
        client?.pointer(down: down, x: x, y: y)
        if down, settings.vibrates { vibration.impactOccurred() }
    }

    // MARK: Homes

    /// The homes to choose from: those this device knows and those on this network, without the ones for tests
    /// unless the user wants them.
    var homes: [String] { Set(zoneNames).union(found.map(\.name)).filter(isOffered).sorted() }

    /// The home in use is always offered, so that the user sees where this panel is.
    private func isOffered(_ name: String) -> Bool {
        settings.showsTestHomes || name == settings.zone
            || !(testZones.contains(name) || found.contains { $0.name == name && $0.isTest })
    }

    /// Follows what servers on this network announce until the calling task is cancelled.
    private func lookForHomes() async {
        for await zones in BonjourZones().zones() {
            found = zones
            self.zones.learn(zones)
            zonesChanged()
        }
    }

    // MARK: Bar

    func openBar() {
        guard !showsSettings else { return }
        settings.knowsBar = true
        showsHint = false
        showsBar = true
    }

    func closeBar() { showsBar = false }

    func openSettings() {
        showsBar = false
        showsSettings = true
    }

    /// Nothing on the screen shows that there is a bar, so the first picture comes with a hint.
    private func explainBar() {
        guard isConnected, !settings.knowsBar, !showsBar, !showsSettings, !asksForName else { return }
        settings.knowsBar = true
        showsHint = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            self?.showsHint = false
        }
    }

    // MARK: Settings

    /// The answer to the question for a name. Nil keeps the device's own.
    func answerName(_ name: String?) {
        asksForName = false
        if let name { settings.panelName = name } else { settings.keepDeviceName() }
        refresh()
        explainBar()
    }

    /// Selects a zone, chosen by the user, by a Home screen quick action, by URL or by location.
    func select(zone name: String) {
        zones.add(name)
        zones.learn(found)
        settings.zone = name
        zonesChanged()
        refresh()
    }

    func remove(zone name: String) {
        zones.remove(name)
        zonesChanged()
        guard settings.zone == name else { return }
        settings.zone = nil
        refresh()
    }

    private func zonesChanged() {
        zoneNames = zones.names
        testZones = zones.tests
        updateQuickActions()
    }

    /// The settings screen was closed, by a button or by a swipe.
    func settingsClosed() {
        location.isOn = settings.selectsByLocation
        updateScreenLock()
        updateQuickActions()
        refresh()
    }

    private func updateScreenLock() {
        let isCharging = [.charging, .full].contains(UIDevice.current.batteryState)
        UIApplication.shared.isIdleTimerDisabled = settings.staysOnWhileCharging && isCharging
    }

    // MARK: Home screen quick actions

    private static let zoneAction = "HomeTouchManager", settingsAction = "Settings"

    func perform(_ action: UIApplicationShortcutItem) {
        if action.type == Self.settingsAction {
            openSettings()
        } else {
            showsSettings = false
            showsBar = false
            select(zone: action.localizedTitle)
        }
    }

    /// iOS shows four at most, so Settings has to be among the first four.
    private func updateQuickActions() {
        let settings = UIApplicationShortcutItem(type: Self.settingsAction,
                                                 localizedTitle: String(localized: "Settings"), localizedSubtitle: nil,
                                                 icon: UIApplicationShortcutIcon(systemImageName: "gearshape"))
        UIApplication.shared.shortcutItems = zoneNames.filter(isOffered).prefix(3).map {
            UIApplicationShortcutItem(type: Self.zoneAction, localizedTitle: $0, localizedSubtitle: nil,
                                      icon: UIApplicationShortcutIcon(systemImageName: "house"))
        } + [settings]
    }
}
