// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "AonsokuKit",
    platforms: [.iOS(.v16), .macOS(.v15)],
    products: [
        .library(
            name: "AonsokuKit",
            targets: ["AonsokuKit"])
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/pointfreeco/swift-perception", exact: "2.0.12"),
        .package(path: "../../native/sdk-swift"),
    ],
    targets: [
        .target(
            name: "AonsokuKit",
            dependencies: [
                // The libtailscale archive only has iOS slices. macOS builds
                // omit it and `TailscaleRuntime` reports the node unavailable.
                .target(name: "CTailscale", condition: .when(platforms: [.iOS])),
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Perception", package: "swift-perception"),
                .product(name: "AonsokuCoreGenerated", package: "sdk-swift"),
                .product(name: "EffectRpcSDK", package: "sdk-swift"),
                .product(name: "QuickJSHost", package: "sdk-swift"),
            ],
            path: "Sources/AonsokuKit",
            resources: [.copy("Audio/Resources/DepthAnythingV2-LICENSE.txt")],
            linkerSettings: [.linkedFramework("Security"), .linkedFramework("SystemConfiguration"), .linkedLibrary("resolv")]
        ),
        .binaryTarget(name: "CTailscale", path: "Vendor/CTailscale.xcframework"),
        .testTarget(
            name: "AonsokuKitTests",
            dependencies: [
                "AonsokuKit",
                .product(name: "AonsokuCoreGenerated", package: "sdk-swift"),
                .product(name: "Perception", package: "swift-perception"),
            ],
            path: "Tests/AonsokuKitTests"),
    ],
    swiftLanguageModes: [.v5]
)
