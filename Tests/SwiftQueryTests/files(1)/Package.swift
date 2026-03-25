// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "SQLiteSwift",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "SQLiteSwift", targets: ["SQLiteSwift"])
    ],
    targets: [
        .target(
            name: "SQLiteSwift",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .testTarget(
            name: "SQLiteSwiftTests",
            dependencies: ["SQLiteSwift"]
        )
    ]
)
