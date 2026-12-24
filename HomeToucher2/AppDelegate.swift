//
//  AppDelegate.swift
//  HomeToucher2
//
//  Created by Yuval Rakavy on 12.10.2015.
//  Copyright © 2015 Yuval Rakavy. All rights reserved.
//

import UIKit
import IQKeyboardManagerSwift

// Process-level entry point. Window ownership and per-scene life cycle
// (foreground/background, URL opens, Home screen shortcuts) live in SceneDelegate.
@main
class AppDelegate: UIResponder, UIApplicationDelegate {

    func application(_: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        IQKeyboardManager.shared.enable = true
        return true
    }

    func application(_: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // Resolves to the "Default Configuration" entry in Info.plist (storyboard + SceneDelegate).
        return UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
    }

    func applicationWillTerminate(_: UIApplication) {
        NSLog("-> applicationWillTerminate");
    }
}
