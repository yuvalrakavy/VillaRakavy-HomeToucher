//
//  SceneDelegate.swift
//  HomeToucher2
//
//  Owns the app's single window scene. UIKit creates the window and loads the
//  Main storyboard's initial HomeTouchViewController for us (UISceneStoryboardFile
//  in Info.plist); this class only forwards scene life-cycle events to it.
//

import UIKit

class SceneDelegate: UIResponder, UIWindowSceneDelegate {

    var window: UIWindow?

    private var homeTouchController: HomeTouchViewController? {
        return window?.rootViewController as? HomeTouchViewController
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        // Launch via Home screen quick action.
        if let shortcut = connectionOptions.shortcutItem {
            homeTouchController?.select(zone: shortcut.localizedTitle)
        }

        // Launch via URL (hometoucher://<manager-name>).
        if let urlContext = connectionOptions.urlContexts.first {
            open(url: urlContext.url)
        }
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        homeTouchController?.enteredBackground()
    }

    // Also called on launch, before the view appears. Nothing happens then.
    func sceneWillEnterForeground(_ scene: UIScene) {
        homeTouchController?.willEnterForeground()
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        if let urlContext = URLContexts.first {
            open(url: urlContext.url)
        }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        homeTouchController?.select(zone: shortcutItem.localizedTitle)
        completionHandler(true)
    }

    private func open(url: URL) {
        if let host = url.host {
            homeTouchController?.select(zone: host)
        }
    }
}
