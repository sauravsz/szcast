// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SzcastAgentControlCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(
            name: "SzcastAgentControlCore",
            targets: ["SzcastAgentControlCore"]
        )
    ],
    targets: [
        .target(
            name: "SzcastAgentControlCore"
        ),
        .testTarget(
            name: "SzcastAgentControlCoreTests",
            dependencies: ["SzcastAgentControlCore"]
        )
    ]
)
