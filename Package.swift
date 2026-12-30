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
        ),
        .executable(
            name: "HabitTollApp",
            targets: ["HabitTollApp"]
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
        .executableTarget(
            name: "HabitTollApp",
            dependencies: ["Core", "Blocker", "HelperCore"],
            path: "Sources/App"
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
        ),
        .testTarget(
            name: "AppTests",
            dependencies: ["HabitTollApp", "HelperCore", "Blocker", "Core"],
            path: "Tests/AppTests"
        )
    ]
)
