// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Mango",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Mango", targets: ["Mango"]),
        .library(name: "MangoKit", targets: ["MangoKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/orlandos-nl/MongoKitten.git", from: "7.9.0"),
    ],
    targets: [
        // All app code lives here so it is testable and snapshot-renderable.
        .target(
            name: "MangoKit",
            dependencies: [
                .product(name: "MongoKitten", package: "MongoKitten"),
            ],
            path: "Sources/MangoKit"
        ),
        // Thin launcher: main.swift only forwards argv to MangoLauncher.
        .executableTarget(
            name: "Mango",
            dependencies: ["MangoKit"],
            path: "Sources/Mango"
        ),
        .testTarget(
            name: "MangoKitTests",
            dependencies: [
                "MangoKit",
                .product(name: "MongoKitten", package: "MongoKitten"),
            ],
            path: "Tests/MangoKitTests"
        ),
    ],
    swiftLanguageVersions: [.v5]
)
