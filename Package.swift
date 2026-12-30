// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "HabitToll",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "Core",
            targets: ["Core"]
        ),
        .library(
            name: "Blocker",
            targets: ["Blocker"]
        )
    ],
    targets: [
        .target(
            name: "Core",
            path: "Sources/Core"
        ),
        .target(
            name: "Blocker",
            dependencies: ["Core"],
            path: "Sources/Blocker"
        ),
        .testTarget(
            name: "CoreTests",
            dependencies: ["Core"],
            path: "Tests/CoreTests"
        ),
        .testTarget(
            name: "BlockerTests",
            dependencies: ["Blocker", "Core"],
            path: "Tests/BlockerTests"
        )
    ]
)
