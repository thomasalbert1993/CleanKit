// swift-tools-version: 6.2
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "CleanKit",
    platforms: [
        .iOS(.v18),
        .macOS(.v15),
        .tvOS(.v18),
        .watchOS(.v11),
        .visionOS(.v2)
    ],
    products: [
        // The SwiftUI layer, re-exporting the core: what an Apple app imports.
        .library(
            name: "CleanKit",
            targets: ["CleanKit"]
        ),
        // The platform-agnostic core (Foundation + Observation): builds on Linux and Android.
        .library(
            name: "CleanKitCore",
            targets: ["CleanKitCore"]
        ),
    ],
    targets: [
        .target(
            name: "CleanKitCore"
        ),
        .target(
            name: "CleanKit",
            dependencies: ["CleanKitCore"]
        ),
        .testTarget(
            name: "CleanKitCoreTests",
            dependencies: ["CleanKitCore"]
        ),
        .testTarget(
            name: "CleanKitTests",
            dependencies: ["CleanKit"]
        ),
    ]
)
