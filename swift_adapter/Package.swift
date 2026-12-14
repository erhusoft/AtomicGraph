// swift-tools-version: 6.0
import Foundation
import PackageDescription

let libAtgPath = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../build-release/libatg.a")
    .standardized
    .path

let package = Package(
    name: "SwiftAttributeGraph",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "SwiftAttributeGraph", targets: ["SwiftAttributeGraph"]),
    ],
    targets: [
        .systemLibrary(
            name: "CAtomicGraph",
            path: "Sources/CAtomicGraph"
        ),
        .target(
            name: "SwiftAttributeGraph",
            dependencies: ["CAtomicGraph"],
            linkerSettings: [
                .unsafeFlags([libAtgPath]),
                .linkedLibrary("c++"),
            ]
        ),
        .testTarget(
            name: "SwiftAttributeGraphTests",
            dependencies: ["SwiftAttributeGraph"]
        ),
    ]
)
