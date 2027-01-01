// swift-tools-version: 6.2
// Copyright © 2024–2027 Yuze Pan. Licensed under the Deck License; see LICENSE.md.

import Foundation
import PackageDescription

// Built once with each engine: see `check`.
let package = Package(
    name: "Interop",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: ProcessInfo.processInfo.environment["DECK_SYNC"] ?? "..")],
    targets: [
        .executableTarget(name: "Peer", dependencies: [.product(name: "DeckSync", package: "DeckSync")], path: "Peer")
    ],
    swiftLanguageModes: [.v6]
)
