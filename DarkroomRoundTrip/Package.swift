// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DarkroomRoundTrip",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "DarkroomRoundTrip", targets: ["DarkroomRoundTrip"])
    ],
    dependencies: [
        .package(path: "../RoundTripKit")
    ],
    targets: [
        // App logic (view models, status text, services wiring). Unit-tested.
        .target(
            name: "DarkroomCore",
            dependencies: [.product(name: "RoundTripKit", package: "RoundTripKit")],
            resources: [.process("Resources")]
        ),
        // Thin SwiftUI shell. Not unit-tested.
        .executableTarget(
            name: "DarkroomRoundTrip",
            dependencies: ["DarkroomCore", .product(name: "RoundTripKit", package: "RoundTripKit")]
        ),
        .testTarget(
            name: "DarkroomCoreTests",
            dependencies: ["DarkroomCore", .product(name: "RoundTripKit", package: "RoundTripKit")]
        )
    ],
    swiftLanguageModes: [.v5]
)
