// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MeetRec",
    defaultLocalization: "ja",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "MeetRecCore",
            targets: ["MeetRecCore"]
        ),
        .executable(
            name: "MeetRec",
            targets: ["MeetRecApp"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", from: "0.9.1"),
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "1.2.0"),
    ],
    targets: [
        .target(
            name: "MeetRecCore",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "WhisperKit", package: "WhisperKit"),
            ],
            path: "Sources/MeetRecCore",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("Security"),
            ]
        ),
        .executableTarget(
            name: "MeetRecApp",
            dependencies: [
                "MeetRecCore",
            ],
            path: "Sources/MeetRecApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
            ]
        ),
        .testTarget(
            name: "MeetRecCoreTests",
            dependencies: [
                "MeetRecCore",
            ],
            path: "Tests/MeetRecCoreTests"
        ),
    ]
)
