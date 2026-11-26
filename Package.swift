// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "HideMyEmailOneClick",
    platforms: [.macOS(.v13)],
    targets: [
        // Networking, cookie and response handling. No UI, fully unit-tested.
        .target(name: "OneClickCore"),
        // The menu bar app: status item, sign-in window, hotkey, Keychain.
        .executableTarget(
            name: "HideMyEmailOneClick",
            dependencies: ["OneClickCore"]
        ),
        .testTarget(
            name: "OneClickCoreTests",
            dependencies: ["OneClickCore"]
        ),
    ]
)
