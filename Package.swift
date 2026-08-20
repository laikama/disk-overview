// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "SpaceHog",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SpaceHog", targets: ["SpaceHog"]),
        // The scanner is useful on its own — it has no AppKit or SwiftUI
        // dependency — so it is published as a library other tools can import.
        .library(name: "SpaceHogCore", targets: ["SpaceHogCore"])
    ],
    targets: [
        .target(
            name: "SpaceHogCore",
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "SpaceHog",
            dependencies: ["SpaceHogCore"],
            resources: [.process("Resources")],
            // Headless scanning/screenshot arguments are a development-only
            // UI harness. They must not exist in a distributed binary, where
            // another local process could try to borrow the app's TCC grants.
            swiftSettings: [.define("SNAPSHOT_DIAGNOSTICS", .when(configuration: .debug))]
        ),
        .testTarget(
            name: "SpaceHogCoreTests",
            dependencies: ["SpaceHogCore"]
        )
    ]
)
