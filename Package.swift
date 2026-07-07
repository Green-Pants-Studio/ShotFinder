// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ShotFinder",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ShotFinderEngine", targets: ["ShotFinderEngine"]),
        .executable(name: "shotfinder", targets: ["shotfinder-cli"]),
        .executable(name: "ShotFinderApp", targets: ["ShotFinderApp"]),
    ],
    targets: [
        .target(
            name: "ShotFinderEngine",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
        .executableTarget(
            name: "shotfinder-cli",
            dependencies: ["ShotFinderEngine"]
        ),
        .executableTarget(
            name: "ShotFinderApp",
            dependencies: ["ShotFinderEngine"]
        ),
        .testTarget(
            name: "ShotFinderEngineTests",
            dependencies: ["ShotFinderEngine"],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
    ]
)
