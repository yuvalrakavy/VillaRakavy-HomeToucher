//
//  SceneDelegate.swift
//  HomeToucher2
//
//  Owns the app's single window. The screens are SwiftUI; UIKit is needed here for the
//  shake, the Home screen quick actions and the panel's picture.
//

import SwiftUI
import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    private let model = PanelModel()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = ShakeWindow(windowScene: scene)
        window.onShake = { [model] in model.openBar() }
        window.rootViewController = PanelHostingController(model: model)
        window.backgroundColor = .black
        window.makeKeyAndVisible()
        self.window = window

        if let action = connectionOptions.shortcutItem { model.perform(action) }
        if let url = connectionOptions.urlContexts.first?.url { open(url) }
    }

    func sceneDidBecomeActive(_ scene: UIScene) { model.becameActive() }

    func sceneDidEnterBackground(_ scene: UIScene) { model.enteredBackground() }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        if let url = contexts.first?.url { open(url) }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        model.perform(shortcutItem)
        completionHandler(true)
    }

    /// hometoucher://<zone name>
    private func open(_ url: URL) {
        if let name = url.host { model.select(zone: name) }
    }
}

/// Panels are made for landscape, so a phone's small screen shows nothing else. Large screens, an iPad's
/// or an open iPhone Duo's, may be held either way.
private final class PanelHostingController: UIHostingController<ContentView> {
    private let model: PanelModel

    init(model: PanelModel) {
        self.model = model
        super.init(rootView: ContentView(model: model))
    }

    @available(*, unavailable)
    required dynamic init?(coder: NSCoder) { fatalError("created in code only") }

    private var isLarge: Bool { traitCollection.horizontalSizeClass == .regular && traitCollection.verticalSizeClass == .regular }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { isLarge ? .all : .landscape }

    override func viewDidLoad() {
        super.viewDidLoad()
        registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) { (self: Self, _) in
            self.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        // Panels take taps and long presses only, so a quick swipe is free for the app, wherever it starts.
        for direction in [UISwipeGestureRecognizer.Direction.down, .up] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped))
            swipe.direction = direction
            view.addGestureRecognizer(swipe)
        }
    }

    @objc private func swiped(_ recognizer: UISwipeGestureRecognizer) {
        if recognizer.direction == .down { model.openBar() } else { model.closeBar() }
    }
}

/// Receives the shake wherever the focus is, also while a sheet is closing.
private final class ShakeWindow: UIWindow {
    var onShake: (() -> Void)?

    override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        if motion == .motionShake { onShake?() }
    }
}
