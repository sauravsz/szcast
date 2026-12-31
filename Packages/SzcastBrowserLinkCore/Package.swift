// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SzcastBrowserLinkCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(
            name: "SzcastBrowserLinkCore",
            targets: ["SzcastBrowserLinkCore"]
        )
    ],
    targets: [
        .target(
            name: "SzcastBrowserLinkCore"
        ),
        .testTarget(
            name: "SzcastBrowserLinkCoreTests",
            dependencies: ["SzcastBrowserLinkCore"]
        )
    ]
)
