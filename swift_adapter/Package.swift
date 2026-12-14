// swift-tools-version: 6.0
import PackageDescription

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
                .unsafeFlags(["../build-release/libatg.a"]),
                .linkedLibrary("c++"),
            ]
        ),
        .testTarget(
            name: "SwiftAttributeGraphTests",
            dependencies: ["SwiftAttributeGraph"]
        ),
    ]
)
