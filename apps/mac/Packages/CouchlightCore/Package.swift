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
        .testTarget(name: "CouchlightCoreTests", dependencies: ["CouchlightCore"]),
    ]
)
