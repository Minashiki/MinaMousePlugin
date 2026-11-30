// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MinaMouse",
    platforms: [
        // Liquid Glass（glassEffect、GlassEffectContainer、.glass 按钮样式）需要 macOS 26；
        // 本 app 只在本机（macOS 27）使用，见 tasks/M3_dispatch_r2.md。
        .macOS("26.0")
    ],
    products: [
        .library(
            name: "MinaMouseCore",
            targets: ["MinaMouseCore"]
        ),
        .executable(
            name: "minamouse-cli",
            targets: ["minamouse-cli"]
        ),
        .library(
            name: "MinaMouseAppModel",
            targets: ["MinaMouseAppModel"]
        ),
        .executable(
            name: "MinaMouse",
            targets: ["MinaMouseApp"]
        ),
    ],
    targets: [
        .target(
            name: "MinaMouseCore",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("CoreFoundation"),
            ]
        ),
        .target(
            name: "MinaMouseCLI",
            dependencies: ["MinaMouseCore"]
        ),
        .executableTarget(
            name: "minamouse-cli",
            dependencies: ["MinaMouseCLI", "MinaMouseCore"]
        ),
        .target(
            name: "MinaMouseAppModel",
            dependencies: ["MinaMouseCore"]
        ),
        .executableTarget(
            name: "MinaMouseApp",
            dependencies: ["MinaMouseAppModel", "MinaMouseCore"]
        ),
        .testTarget(
            name: "MinaMouseCoreTests",
            dependencies: ["MinaMouseCore", "MinaMouseCLI"],
            swiftSettings: [
                // CLT 6.4.2 的默认构建系统不会稳定地注入 Testing 宏插件路径，
                // 不加这一行时 swift test 约 2/3 会报 "plugin for module 'TestingMacros' not found"
                // （实测见 tasks/M1_review_r2.md 第 3 节）。
                .unsafeFlags([
                    "-plugin-path",
                    "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing",
                ])
            ]
        ),
        .testTarget(
            name: "MinaMouseAppModelTests",
            dependencies: ["MinaMouseAppModel", "MinaMouseCore"],
            swiftSettings: [
                // CLT 6.4.2 的默认构建系统不会稳定地注入 Testing 宏插件路径，
                // 不加这一行时 swift test 约 2/3 会报 "plugin for module 'TestingMacros' not found"
                // （实测见 tasks/M1_review_r2.md 第 3 节）。
                .unsafeFlags([
                    "-plugin-path",
                    "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing",
                ])
            ]
        ),
    ]
)
