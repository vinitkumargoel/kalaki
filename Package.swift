// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Kalaki",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Kalaki", targets: ["Kalaki"]),
        .library(name: "KalakiKit", targets: ["KalakiKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/orlandos-nl/MongoKitten.git", from: "7.9.0"),
    ],
    targets: [
        // All app code lives here so it is testable and snapshot-renderable.
        .target(
            name: "KalakiKit",
            dependencies: [
                .product(name: "MongoKitten", package: "MongoKitten"),
            ],
            path: "Sources/KalakiKit"
        ),
        // Thin launcher: main.swift only forwards argv to KalakiLauncher.
        .executableTarget(
            name: "Kalaki",
            dependencies: ["KalakiKit"],
            path: "Sources/Kalaki"
        ),
        .testTarget(
            name: "KalakiKitTests",
            dependencies: [
                "KalakiKit",
                .product(name: "MongoKitten", package: "MongoKitten"),
            ],
            path: "Tests/KalakiKitTests"
        ),
    ],
    swiftLanguageVersions: [.v5]
)
