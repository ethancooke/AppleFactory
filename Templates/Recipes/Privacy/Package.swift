// swift-tools-version: 6.2
import PackageDescription

let approachableConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let librarySwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6)
] + approachableConcurrency

let package = Package(
    name: "PrivacyRecipes",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "PrivacyRecipes", targets: ["PrivacyRecipes"])
    ],
    targets: [
        .target(
            name: "PrivacyRecipes",
            swiftSettings: librarySwiftSettings
        ),
        .testTarget(
            name: "PrivacyRecipesTests",
            dependencies: ["PrivacyRecipes"],
            swiftSettings: librarySwiftSettings
        ),
    ]
)
