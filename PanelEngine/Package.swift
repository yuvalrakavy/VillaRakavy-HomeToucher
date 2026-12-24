// swift-tools-version: 6.0
import PackageDescription

// Everything between the app's screens and a HomeTouch server. It has no UI, so its tests run on the Mac.
let package = Package(
    name: "PanelEngine",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "PanelEngine", targets: ["PanelEngine"])],
    targets: [
        .target(name: "PanelEngine"),
        .testTarget(name: "PanelEngineTests", dependencies: ["PanelEngine"]),
    ]
)
