// swift-tools-version: 6.0
// SPDX-License-Identifier: AGPL-3.0-or-later

import PackageDescription

let package = Package(
    name: "myPins",
    platforms: [
        .macOS(.v14), .iOS(.v17)
    ],
    products: [
        .library(
            name: "MyPinsCore",
            targets: ["MyPinsCore"]
        ),
        .executable(
            name: "myPins",
            targets: ["MyPinsApp"]
        )
    ],
    targets: [
        .target(
            name: "MyPinsCore",
            resources: [.copy("StreamSupport")],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("Security"),
                .linkedFramework("CryptoKit"),
                .linkedFramework("AppKit", .when(platforms: [.macOS])),
                .linkedFramework("LocalAuthentication")
            ]
        ),
        .executableTarget(
            name: "MyPinsApp",
            dependencies: ["MyPinsCore"],
            linkerSettings: [
                .linkedFramework("AVKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("LocalAuthentication")
            ]
        ),
        .testTarget(
            name: "MyPinsCoreTests",
            dependencies: ["MyPinsCore"]
        )
    ]
)
