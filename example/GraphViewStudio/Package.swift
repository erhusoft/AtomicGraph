// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GraphView Studio",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "GraphView Studio", targets: ["GraphViewStudio"]),
    ],
    dependencies: [
        .package(path: "../../bindings/swift"),
        .package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "601.0.1"),
        // The `swift-6.2.4-RELEASE` tag, matching the Swift 6.2.4 toolchain whose `libIndexStore.dylib` it loads.
        .package(url: "https://github.com/swiftlang/indexstore-db.git", revision: "cf29ef4e5e5243a3b6f518d72c6e527b5290375a"),
    ],
    targets: [
        .executableTarget(
            name: "GraphViewStudio",
            dependencies: [
                .product(name: "AtomicGraph", package: "swift"),
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "IndexStoreDB", package: "indexstore-db"),
            ]
        ),
    ]
)
