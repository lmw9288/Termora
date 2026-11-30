// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeuralTermCore",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "NeuralTermCore",
            targets: ["NeuralTermCore"]
        )
    ],
    targets: [
        .target(
            name: "CNeuralPTY",
            publicHeadersPath: "include"
        ),
        .target(
            name: "NeuralTermCore",
            dependencies: ["CNeuralPTY"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "NeuralTermCoreTests",
            dependencies: ["NeuralTermCore"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
