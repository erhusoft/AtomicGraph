// swift-tools-version: 6.0
import Foundation
import PackageDescription

#if os(Windows)
let libAtgFilename = "atg.lib"
#else
let libAtgFilename = "libatg.a"
#endif

let libAtgPath = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .appendingPathComponent("../../build-release/\(libAtgFilename)")
    .standardized
    .path

#if os(Windows)
let platformLinkerSettings: [LinkerSetting] = [
    .unsafeFlags([libAtgPath]),
    .linkedLibrary("Ws2_32"),
]
#else
let platformLinkerSettings: [LinkerSetting] = [
    .unsafeFlags([libAtgPath]),
    .linkedLibrary("c++"),
]
#endif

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
            linkerSettings: platformLinkerSettings
        ),
        .testTarget(
            name: "AtomicGraphTests",
            dependencies: ["AtomicGraph"]
        ),
    ]
)
