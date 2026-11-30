// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MinaMouse",
    platforms: [
        .macOS(.v14)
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
    ]
)
