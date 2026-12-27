// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CouchlightCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CouchlightCore", targets: ["CouchlightCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.1")
    ],
    targets: [
        .target(
            name: "CouchlightCore", dependencies: [.product(name: "GRDB", package: "GRDB.swift")]),
        // Prints how a folder would be sorted, for checking the name parser on real files.
        .executableTarget(name: "list-library", dependencies: ["CouchlightCore"]),
        .testTarget(name: "CouchlightCoreTests", dependencies: ["CouchlightCore"]),
    ]
)
