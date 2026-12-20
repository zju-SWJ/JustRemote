// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "JustRemote",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "JustRemoteCore",
            targets: ["JustRemoteCore"]
        ),
        .executable(
            name: "JustRemote",
            targets: ["JustRemoteApp"]
        )
    ],
    dependencies: [
        // Linked ONLY to the macOS menu-bar app wrapper; JustRemoteCore remains 100% zero-dependency.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.4")
    ],
    targets: [
        .target(
            name: "CGVirtualDisplayShim",
            path: "Sources/CGVirtualDisplayShim",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("CoreGraphics")
            ]
        ),
        .target(
            name: "JustRemoteCore",
            dependencies: ["CGVirtualDisplayShim"],
            path: "Sources/JustRemoteCore"
        ),
        .executableTarget(
            name: "JustRemoteApp",
            dependencies: [
                "JustRemoteCore",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/JustRemoteApp"
        ),
        .testTarget(
            name: "JustRemoteCoreTests",
            dependencies: ["JustRemoteCore"],
            path: "Tests/JustRemoteCoreTests"
        )
    ]
)
