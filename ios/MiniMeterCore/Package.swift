// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MiniMeterCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MiniMeterCore", targets: ["MiniMeterCore"]),
    ],
    targets: [
        .target(
            name: "MiniMeterCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "MiniMeterCheck",
            dependencies: ["MiniMeterCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MiniMeterCoreTests",
            dependencies: ["MiniMeterCore"],
            exclude: ["Golden", "opnames.txt"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
