// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CCRec",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "CCRecCore", targets: ["CCRecCore"]),
        .executable(name: "ccrec", targets: ["CCRecCLI"]),
        .executable(name: "CCRecApp", targets: ["CCRecApp"]),
    ],
    targets: [
        .target(
            name: "CCRecCore",
            path: "Sources/CCRecCore"
        ),
        .executableTarget(
            name: "CCRecCLI",
            dependencies: ["CCRecCore"],
            path: "Sources/CCRecCLI"
        ),
        .executableTarget(
            name: "CCRecApp",
            dependencies: ["CCRecCore"],
            path: "Sources/CCRecApp"
        ),
        .testTarget(
            name: "CCRecCoreTests",
            dependencies: ["CCRecCore"],
            path: "Tests/CCRecCoreTests"
        ),
        .testTarget(
            name: "CCRecAppTests",
            dependencies: ["CCRecApp", "CCRecCore"],
            path: "Tests/CCRecAppTests"
        ),
    ]
)
