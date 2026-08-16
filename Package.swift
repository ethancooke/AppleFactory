// swift-tools-version: 6.2
// AppTemplate — a native macOS (Apple Silicon, macOS 14+) app template.
// Swift 6 strict concurrency. SwiftUI-first. AppKit only where SwiftUI is insufficient.
//
// This is a TEMPLATE: clone, then run `Scripts/rename.sh "MyApp" "com.myapp"` to rebrand
// every target, module, and bundle identifier in one step.

import PackageDescription

// Xcode 26's Approachable Concurrency defaults (SE-0461, SE-0470). Applied to every
// target so isolation behaves the same in the app, core, and tests.
let approachableConcurrency: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let librarySwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6)
] + approachableConcurrency

// The executable is a SwiftUI app. Match Xcode 26's new-app default: infer @MainActor
// unless a type opts out. Core stays nonisolated so actors and Sendable models remain
// the teaching default there.
let executableSwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .defaultIsolation(MainActor.self),
] + approachableConcurrency

let appTestSwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .defaultIsolation(MainActor.self),
] + approachableConcurrency

let package = Package(
    name: "AppTemplate",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AppTemplate", targets: ["AppTemplate"]),
        .library(name: "AppTemplateCore", targets: ["AppTemplateCore"]),
    ],
    dependencies: [
        // Add SPM dependencies here, e.g.:
        // .package(url: "https://github.com/apple/swift-atomics.git", from: "1.2.0"),
    ],
    targets: [
        .target(
            name: "AppTemplateCore",
            dependencies: [],
            swiftSettings: librarySwiftSettings
        ),
        .executableTarget(
            name: "AppTemplate",
            dependencies: ["AppTemplateCore"],
            swiftSettings: executableSwiftSettings
        ),
        .testTarget(
            name: "AppTemplateCoreTests",
            dependencies: ["AppTemplateCore"],
            swiftSettings: librarySwiftSettings
        ),
        .testTarget(
            name: "AppTemplateTests",
            dependencies: ["AppTemplate"],
            swiftSettings: appTestSwiftSettings
        ),
    ]
)
