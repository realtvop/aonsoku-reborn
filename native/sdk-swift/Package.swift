// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "AonsokuSwiftSDK",
    platforms: [.iOS(.v16), .macOS("15.0")],
    products: [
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
        .testTarget(
            name: "EffectRpcSDKTests",
            dependencies: ["EffectRpcSDK", "QuickJSHost"],
            exclude: ["Fixtures"],
            resources: [.copy("Generated/contract-vectors.json")]
        ),
    ],
    cLanguageStandard: .gnu11
)
