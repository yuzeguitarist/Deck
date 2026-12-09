// swift-tools-version: 6.2
// Copyright © 2024–2026 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import PackageDescription

let package = Package(
    name: "DeckSync",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "DeckSync", targets: ["DeckSync"])
    ],
    targets: [
        .target(
            name: "DeckPQ",
            exclude: ["upstream"],
            sources: ["src"],
            cSettings: [.headerSearchPath("upstream/mlkem-native/mlkem"), .headerSearchPath("upstream/mldsa-native/mldsa")]
        ),
        .target(
            name: "DeckSync",
            dependencies: ["DeckPQ"],
            swiftSettings: [
                .enableUpcomingFeature("ExistentialAny"),
                .enableUpcomingFeature("InternalImportsByDefault"),
                .enableUpcomingFeature("MemberImportVisibility"),
            ],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .testTarget(name: "DeckSyncTests", dependencies: ["DeckSync", "DeckPQ"], resources: [.copy("Vectors")]),
    ],
    swiftLanguageModes: [.v6]
)
