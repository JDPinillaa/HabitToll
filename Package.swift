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
        ),
        .library(
            name: "HelperCore",
            targets: ["HelperCore"]
        ),
        .executable(
            name: "HabitTollHelper",
            targets: ["HabitTollHelper"]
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
        .target(
            name: "HelperCore",
            dependencies: ["Core", "Blocker"],
            path: "Sources/HelperCore"
        ),
        .executableTarget(
            name: "HabitTollHelper",
            dependencies: ["Core", "Blocker", "HelperCore"],
            path: "Sources/Helper"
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
        ),
        .testTarget(
            name: "HelperTests",
            dependencies: ["HelperCore", "Blocker", "Core"],
            path: "Tests/HelperTests"
        )
    ]
)
