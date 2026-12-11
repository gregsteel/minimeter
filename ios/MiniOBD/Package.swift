// swift-tools-version: 6.0
import PackageDescription

// UI + session logic as a plain library so it also builds with the macOS toolchain.
// The iOS app target lives in the Xcode project (see README.md) and links `MiniOBDUI`.
let package = Package(
    name: "MiniOBD",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MiniOBDUI", targets: ["MiniOBDUI"]),
    ],
    dependencies: [
        .package(path: "../MiniOBDCore"),
    ],
    targets: [
        .target(
            name: "MiniOBDUI",
            dependencies: [.product(name: "MiniOBDCore", package: "MiniOBDCore")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
