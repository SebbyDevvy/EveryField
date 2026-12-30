// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "EveryField",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17), .watchOS(.v10), .visionOS(.v1)],
    products: [
        .library(name: "EveryField", targets: ["EveryField"])
    ],
    targets: [
        .target(name: "EveryField"),
        .testTarget(name: "EveryFieldTests", dependencies: ["EveryField"])
    ]
)
