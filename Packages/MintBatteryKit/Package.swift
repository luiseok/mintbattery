// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MintBatteryKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "Measurement", targets: ["Measurement"]),
    ],
    targets: [
        .target(name: "Measurement"),
        .testTarget(name: "MeasurementTests", dependencies: ["Measurement"]),
    ]
)
