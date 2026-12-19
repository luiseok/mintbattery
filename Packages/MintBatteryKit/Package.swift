// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MintBatteryKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "Measurement", targets: ["Measurement"]),
        .library(name: "History", targets: ["History"]),
        .library(name: "Monitoring", targets: ["Monitoring"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.1"),
    ],
    targets: [
        .target(name: "CStorageBridge", linkerSettings: [.linkedFramework("IOKit")]),
        .target(name: "Measurement", dependencies: ["CStorageBridge"]),
        .target(name: "History", dependencies: ["Measurement", .product(name: "GRDB", package: "GRDB.swift")]),
        .target(name: "Monitoring", dependencies: ["Measurement", "History"]),
        .testTarget(name: "MeasurementTests", dependencies: ["Measurement"]),
        .testTarget(name: "HistoryTests", dependencies: ["History", .product(name: "GRDB", package: "GRDB.swift")]),
        .testTarget(name: "MonitoringTests", dependencies: ["Monitoring", .product(name: "GRDB", package: "GRDB.swift")]),
    ]
)
