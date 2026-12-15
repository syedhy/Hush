// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "FluidAudioShim",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "FluidAudioShim",
            targets: ["FluidAudioShim"]
        )
    ],
    dependencies: [
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            exact: "0.18.7",
            traits: []
        )
    ],
    targets: [
        .target(
            name: "FluidAudioShim",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio")
            ]
        )
    ]
)
