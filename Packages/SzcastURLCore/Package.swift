// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SzcastURLCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(
            name: "SzcastURLCore",
            targets: ["SzcastURLCore"]
        )
    ],
    targets: [
        .target(
            name: "SzcastURLCore"
        ),
        .testTarget(
            name: "SzcastURLCoreTests",
            dependencies: ["SzcastURLCore"]
        )
    ]
)
