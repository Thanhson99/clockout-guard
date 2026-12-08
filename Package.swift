// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ClockOutGuard",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GuardCore", targets: ["GuardCore"]),
        .executable(name: "ClockOutGuard", targets: ["ClockOutGuard"]),
        .executable(name: "clockout-native-host", targets: ["NativeHost"])
    ],
    targets: [
        .target(name: "GuardCore", path: "app/ClockOutGuard", exclude: ["Application", "Features", "Resources"], sources: ["Core", "Infrastructure"]),
        .executableTarget(name: "ClockOutGuard", dependencies: ["GuardCore"], path: "app/ClockOutGuard", exclude: ["Core", "Infrastructure", "Resources"], sources: ["Application", "Features", "Resources"]),
        .executableTarget(name: "NativeHost", dependencies: ["GuardCore"], path: "native-host"),
        .testTarget(name: "GuardCoreTests", dependencies: ["GuardCore"], path: "tests/Unit")
    ]
)
