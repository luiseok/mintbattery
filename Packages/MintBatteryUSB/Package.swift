// swift-tools-version: 6.2
import Foundation
import PackageDescription

/// libimobiledevice first, then what it needs.
let libraries = ["libimobiledevice", "libplist", "libusbmuxd", "libimobiledevice-glue", "libssl", "libcrypto"]

// They are not in the repository. SwiftPM does not say where they come from, and it would remember
// a package without them.
for library in libraries
where !FileManager.default.fileExists(atPath: "\(Context.packageDirectory)/Vendor/\(library).xcframework") {
    fatalError("The USB libraries are missing. Run Scripts/build-usb-libs.sh in the folder of the repository.")
}

let package = Package(
    name: "MintBatteryUSB",
    platforms: [.macOS(.v14)],
    products: [.library(name: "USBDevices", targets: ["USBDevices"])],
    dependencies: [.package(path: "../MintBatteryKit")],
    targets: libraries.map { .binaryTarget(name: $0, path: "Vendor/\($0).xcframework") } + [
        .target(name: "CUSBBridge", dependencies: libraries.map { .byName(name: $0) }),
        .target(name: "USBDevices", dependencies: [
            "CUSBBridge",
            .product(name: "Measurement", package: "MintBatteryKit"),
            .product(name: "Monitoring", package: "MintBatteryKit"),
        ]),
        .testTarget(name: "USBDevicesTests", dependencies: ["USBDevices", "CUSBBridge"]),
    ]
)
