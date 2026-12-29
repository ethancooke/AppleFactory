// swift-tools-version: 6.2
// __DISPLAY_NAME__ — a native macOS (Apple Silicon, macOS 14+) desktop app.
// Swift 6 strict concurrency. SwiftUI-first. AppKit only where SwiftUI is insufficient.

import PackageDescription

let approachableConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let librarySwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6)
] + approachableConcurrency

let executableSwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .defaultIsolation(MainActor.self),
] + approachableConcurrency

let appTestSwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .defaultIsolation(MainActor.self),
] + approachableConcurrency

let package = Package(
    name: "__MODULE__",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "__MODULE__", targets: ["__MODULE__"]),
        .library(name: "__MODULE__Core", targets: ["__MODULE__Core"]),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "__MODULE__Core",
            dependencies: [],
            resources: [
                .process("Resources")
            ],
            swiftSettings: librarySwiftSettings
        ),
        .executableTarget(
            name: "__MODULE__",
            dependencies: ["__MODULE__Core"],
            resources: [
                .process("Resources")
            ],
            swiftSettings: executableSwiftSettings
        ),
        .testTarget(
            name: "__MODULE__CoreTests",
            dependencies: ["__MODULE__Core"],
            swiftSettings: librarySwiftSettings
        ),
        .testTarget(
            name: "__MODULE__Tests",
            dependencies: ["__MODULE__"],
            swiftSettings: appTestSwiftSettings
        ),
    ]
)
