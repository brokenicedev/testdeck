// swift-tools-version: 6.0
import PackageDescription

/// TestDeck's logic: model, persistence, discovery, drivers, execution, parsers.
/// No SwiftUI here, so everything is testable with `swift test`.
let package = Package(
    name: "TestDeckKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TestDeckKit", targets: ["TestDeckKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.12.1"),
        .package(path: "../../../DeckKit"),
    ],
    targets: [
        .target(name: "TestDeckKit", dependencies: [
            .product(name: "GRDB", package: "GRDB.swift"),
            .product(name: "DeckProcess", package: "DeckKit"),
            .product(name: "DeckLocalization", package: "DeckKit"),
        ]),
        .testTarget(name: "TestDeckKitTests", dependencies: ["TestDeckKit"], resources: [.copy("Fixtures")]),
    ]
)
