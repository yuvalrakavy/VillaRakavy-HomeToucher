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

    // sceneWillEnterForeground also fires on the very first launch (unlike the old
    // applicationWillEnterForeground), where the view controller is already starting
    // its own connection. Skip that first call so reconnect() only runs when the app
    // actually returns from the background.
    private var hasBeenInForeground = false

    private var homeTouchController: HomeTouchViewController? {
        return window?.rootViewController as? HomeTouchViewController
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        // Launch via Home screen quick action.
        if let shortcut = connectionOptions.shortcutItem {
            homeTouchController?.changeCurrentHomeTouchManager(name: shortcut.localizedTitle)
        }

        // Launch via URL (hometoucher://<manager-name>).
        if let urlContext = connectionOptions.urlContexts.first {
            open(url: urlContext.url)
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        NSLog("-> sceneWillResignActive");
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        NSLog("-> sceneDidEnterBackground");
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        guard hasBeenInForeground else {
            hasBeenInForeground = true
            return
        }

        NSLog("-> sceneWillEnterForeground: calling homeTouchController?.reconnect()");
        homeTouchController?.reconnect()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        NSLog("-> sceneDidBecomeActive");
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        if let urlContext = URLContexts.first {
            open(url: urlContext.url)
        }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        homeTouchController?.changeCurrentHomeTouchManager(name: shortcutItem.localizedTitle)
        completionHandler(true)
    }

    private func open(url: URL) {
        if let host = url.host {
            homeTouchController?.changeCurrentHomeTouchManager(name: host)
        }
    }
}
