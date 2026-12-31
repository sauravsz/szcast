// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SzcastNotesCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(
            name: "SzcastNotesCore",
            targets: ["SzcastNotesCore"]
        )
    ],
    targets: [
        .target(
            name: "SzcastNotesCore"
        ),
        .testTarget(
            name: "SzcastNotesCoreTests",
            dependencies: ["SzcastNotesCore"]
        )
    ]
)
