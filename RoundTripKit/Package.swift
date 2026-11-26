// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RoundTripKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RoundTripKit", targets: ["RoundTripKit"])
    ],
    targets: [
        .target(name: "RoundTripKit"),
        .testTarget(
            name: "RoundTripKitTests",
            dependencies: ["RoundTripKit"]
        )
    ],
    swiftLanguageModes: [.v5]
)
