// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AonsokuSwiftSDK",
    platforms: [.iOS(.v16), .macOS("15.0")],
    products: [
        .library(name: "AonsokuCoreGenerated", targets: ["AonsokuCoreGenerated"]),
        .library(name: "CQuickJS", targets: ["CQuickJS"]),
        .library(name: "EffectRpcSDK", targets: ["EffectRpcSDK"]),
        .library(name: "QuickJSHost", targets: ["QuickJSHost"]),
    ],
    targets: [
        .target(
            name: "CQuickJS",
            publicHeadersPath: "include",
            cSettings: [.define("_GNU_SOURCE"), .define("QUICKJS_NG_BUILD")]
        ),
        .target(name: "EffectRpcSDK"),
        .target(name: "QuickJSHost", dependencies: ["CQuickJS", "EffectRpcSDK"]),
        .target(
            name: "AonsokuCoreGenerated",
            dependencies: ["EffectRpcSDK"],
            resources: [.copy("Resources/aonsoku-core.bundle.js")]
        ),
        .testTarget(
            name: "EffectRpcSDKTests",
            dependencies: ["AonsokuCoreGenerated", "EffectRpcSDK", "QuickJSHost"],
            exclude: ["Fixtures/duplex.ts"],
            resources: [
                .copy("Generated/contract-vectors.json"),
                .copy("Fixtures/core-contract-vectors.json"),
            ]
        ),
    ],
    cLanguageStandard: .gnu11
)
