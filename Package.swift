// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "DroidDeck",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "DroidDeckCore",
            targets: ["DroidDeckCore"]
        ),
        .executable(
            name: "DroidDeck",
            targets: ["DroidDeck"]
        )
    ],
    targets: [
        .target(
            name: "DroidDeckCore",
            path: "Sources/DroidDeckCore"
        ),
        .executableTarget(
            name: "DroidDeck",
            dependencies: ["DroidDeckCore"],
            path: "Sources/DroidDeck"
        ),
        .testTarget(
            name: "DroidDeckTests",
            dependencies: ["DroidDeckCore"],
            path: "Tests/DroidDeckTests"
        )
    ]
)
