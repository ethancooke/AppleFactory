// swift-tools-version: 6.2

import PackageDescription

let approachableConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let swiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6)
] + approachableConcurrency

let package = Package(
    name: "FactoryCLI",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "factory-cli", targets: ["FactoryCLI"]),
        .library(name: "FactoryCore", targets: ["FactoryCore"]),
    ],
    targets: [
        .target(
            name: "FactoryCore",
            dependencies: [],
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "FactoryCLI",
            dependencies: ["FactoryCore"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "FactoryCLITests",
            dependencies: ["FactoryCore"],
            swiftSettings: swiftSettings
        ),
    ]
)
