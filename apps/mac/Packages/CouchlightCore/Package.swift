// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CouchlightCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CouchlightCore", targets: ["CouchlightCore"])
    ],
    targets: [
        .target(name: "CouchlightCore"),
        // Prints how a folder would be sorted, for checking the name parser on real files.
        .executableTarget(name: "list-library", dependencies: ["CouchlightCore"]),
        .testTarget(name: "CouchlightCoreTests", dependencies: ["CouchlightCore"]),
    ]
)
