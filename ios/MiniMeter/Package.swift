// swift-tools-version: 6.0
import PackageDescription

// UI + session logic as a plain library so it also builds with the macOS toolchain.
// The iOS app target lives in the Xcode project (see README.md) and links `MiniMeterUI`.
let package = Package(
    name: "MiniMeter",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MiniMeterUI", targets: ["MiniMeterUI"]),
    ],
    dependencies: [
        .package(path: "../MiniMeterCore"),
    ],
    targets: [
        .target(
            name: "MiniMeterUI",
            dependencies: [.product(name: "MiniMeterCore", package: "MiniMeterCore")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
