// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Mouseaim",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "MacMouseCore", targets: ["MacMouseCore"]),
        .executable(name: "Mouseaim", targets: ["MacMouseApp"])
    ],
    targets: [
        .target(
            name: "MacMouseCore",
            path: "Sources/MacMouseCore"
        ),
        .executableTarget(
            name: "MacMouseApp",
            dependencies: ["MacMouseCore"],
            path: "Sources/MacMouseApp"
        ),
        .testTarget(
            name: "MacMouseCoreTests",
            dependencies: ["MacMouseCore"],
            path: "Tests/MacMouseCoreTests"
        ),
        .testTarget(
            name: "MacMouseAppTests",
            dependencies: ["MacMouseApp", "MacMouseCore"],
            path: "Tests/MacMouseAppTests"
        )
    ]
)
