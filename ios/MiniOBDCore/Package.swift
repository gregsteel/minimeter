// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MiniOBDCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MiniOBDCore", targets: ["MiniOBDCore"]),
    ],
    targets: [
        .target(
            name: "MiniOBDCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "MiniOBDCheck",
            dependencies: ["MiniOBDCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "MiniOBDCoreTests",
            dependencies: ["MiniOBDCore"],
            exclude: ["Golden", "opnames.txt"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
