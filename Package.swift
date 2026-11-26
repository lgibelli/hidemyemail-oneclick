// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "HideMyEmailOneClick",
    platforms: [.macOS(.v13)],
    dependencies: [
        // Self-updates. The package pins the framework archive by checksum.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        // Networking, cookie and response handling. No UI, fully unit-tested.
        .target(name: "OneClickCore"),
        // The menu bar app: status item, sign-in window, hotkey, Keychain, updates.
        .executableTarget(
            name: "HideMyEmailOneClick",
            dependencies: ["OneClickCore", .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [
                // Sparkle.framework is embedded in Contents/Frameworks.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
        ),
        .testTarget(
            name: "OneClickCoreTests",
            dependencies: ["OneClickCore"]
        ),
    ]
)
