// swift-tools-version:6.3
//
// This source file is part of the Grove open-source project
//
// SPDX-FileCopyrightText: 2026 Stanford University and the project authors (see CONTRIBUTORS.md)
//
// SPDX-License-Identifier: MIT
//

import PackageDescription


let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault")
]

let package = Package(
    name: "OpenAPIPreprocessor",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        // Pinned exactly: the formatting of the committed specification depends on the Yams version.
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.3.0")
    ],
    targets: [
        .executableTarget(
            name: "OpenAPIPreprocessor",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
                .product(name: "Yams", package: "Yams")
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "OpenAPIPreprocessorTests",
            dependencies: [
                .target(name: "OpenAPIPreprocessor"),
                .product(name: "Yams", package: "Yams")
            ],
            swiftSettings: swiftSettings
        )
    ]
)
