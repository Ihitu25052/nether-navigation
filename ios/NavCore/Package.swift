// swift-tools-version: 5.9
// NavCore: data contract v0 + guidance engine (no UIKit, tested with `swift test`).
// WatchWire: the ABI 1.4 K-session transport, vendored from fmctools/companion WireKit (MIT).
import PackageDescription

let package = Package(
    name: "NavCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "NavCore", targets: ["NavCore"]),
        .library(name: "WatchWire", targets: ["WatchWire"]),
    ],
    targets: [
        .target(name: "NavCore"),
        .target(name: "WatchWire"),
        .testTarget(name: "WatchWireTests", dependencies: ["WatchWire"], resources: [.copy("vectors.json")]),
        .testTarget(name: "NavCoreTests", dependencies: ["NavCore", "WatchWire"], resources: [.copy("golden.json"), .copy("gscreen-golden.json"), .copy("osm-golden.json"), .copy("apple-golden.json"), .copy("blend-golden.json"), .copy("junction-golden.json"), .copy("vector-golden.json"), .copy("vi-guide-golden.json"), .copy("mvt-golden.json"), .copy("fuse-golden.json")]),
    ]
)
