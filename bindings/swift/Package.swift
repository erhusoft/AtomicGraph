// swift-tools-version: 6.0
import Foundation
import PackageDescription

let libAtgPath = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../../build-release/libatg.a")
    .standardized
    .path

let package = Package(
    name: "AtomicGraph",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "AtomicGraph", targets: ["AtomicGraph"]),
    ],
    targets: [
        .systemLibrary(
            name: "CAtomicGraph",
            path: "Sources/CAtomicGraph"
        ),
        .target(
            name: "AtomicGraph",
            dependencies: ["CAtomicGraph"],
            linkerSettings: [
                .unsafeFlags([libAtgPath]),
                .linkedLibrary("c++"),
            ]
        ),
        .testTarget(
            name: "AtomicGraphTests",
            dependencies: ["AtomicGraph"]
        ),
    ]
)
