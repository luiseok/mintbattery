// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MintBatteryKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "Measurement", targets: ["Measurement"]),
    ],
    targets: [
        .target(name: "CStorageBridge", linkerSettings: [.linkedFramework("IOKit")]),
        .target(name: "Measurement", dependencies: ["CStorageBridge"]),
        .testTarget(name: "MeasurementTests", dependencies: ["Measurement"]),
    ]
)
