// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Kalki",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Kalki", targets: ["Kalki"]),
        .library(name: "KalkiKit", targets: ["KalkiKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/orlandos-nl/MongoKitten.git", from: "7.9.0"),
    ],
    targets: [
        // All app code lives here so it is testable and snapshot-renderable.
        .target(
            name: "KalkiKit",
            dependencies: [
                .product(name: "MongoKitten", package: "MongoKitten"),
            ],
            path: "Sources/KalkiKit"
        ),
        // Thin launcher: main.swift only forwards argv to KalkiLauncher.
        .executableTarget(
            name: "Kalki",
            dependencies: ["KalkiKit"],
            path: "Sources/Kalki"
        ),
        .testTarget(
            name: "KalkiKitTests",
            dependencies: [
                "KalkiKit",
                .product(name: "MongoKitten", package: "MongoKitten"),
            ],
            path: "Tests/KalkiKitTests"
        ),
    ],
    swiftLanguageVersions: [.v5]
)
