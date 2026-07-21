// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Mango",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/orlandos-nl/MongoKitten.git", from: "7.9.0"),
    ],
    targets: [
        .executableTarget(
            name: "Mango",
            dependencies: [
                .product(name: "MongoKitten", package: "MongoKitten"),
            ],
            path: "Sources/Mango"
        ),
    ]
)
