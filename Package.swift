// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "MeterCore",
    platforms: [.macOS(.v13)],
    products: [.library(name: "MeterCore", targets: ["MeterCore"])],
    targets: [
        .target(name: "MeterCore", path: "Core"),
        .testTarget(name: "MeterCoreTests", dependencies: ["MeterCore"], path: "Tests/MeterCoreTests")
    ]
)
