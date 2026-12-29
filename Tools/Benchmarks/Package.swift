// swift-tools-version: 6.2
// Standalone release-mode benchmark harness for the desktop preset's LocalTextAnalyzer.
// Kept outside the root Package.swift so default template builds stay lightweight.

import PackageDescription

let approachableConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let librarySwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6)
] + approachableConcurrency

let package = Package(
    name: "AppleFactoryBenchmarks",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "TextAnalysisBench", targets: ["TextAnalysisBench"]),
    ],
    targets: [
        .target(
            name: "BenchmarkCore",
            swiftSettings: librarySwiftSettings
        ),
        .executableTarget(
            name: "TextAnalysisBench",
            dependencies: ["BenchmarkCore"],
            swiftSettings: librarySwiftSettings
        ),
        .testTarget(
            name: "BenchmarkTests",
            dependencies: ["BenchmarkCore"],
            swiftSettings: librarySwiftSettings
        ),
    ]
)
