// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PictureBridge",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "PictureBridge", targets: ["PictureBridge"])],
    targets: [
        .target(name: "BridgeCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "PictureBridge", dependencies: ["BridgeCore"]),
        .testTarget(name: "BridgeCoreTests", dependencies: ["BridgeCore"]),
        .testTarget(name: "PictureBridgeTests", dependencies: ["PictureBridge", "BridgeCore"])
    ]
)
