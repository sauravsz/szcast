// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SzcastCalcCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(
            name: "SzcastCalcCore",
            targets: ["SzcastCalcCore"]
        )
    ],
    dependencies: [
        .package(path: "../SzcastURLCore")
    ],
    targets: [
        .target(
            name: "SzcastCalcCore",
            dependencies: ["SzcastURLCore"]
        ),
        .testTarget(
            name: "SzcastCalcCoreTests",
            dependencies: ["SzcastCalcCore"]
        )
    ]
)
