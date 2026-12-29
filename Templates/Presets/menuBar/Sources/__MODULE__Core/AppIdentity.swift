import Foundation

public struct AppIdentity: Sendable, Equatable {
    public let displayName: String
    public let moduleName: String
    public let bundleIdentifier: String
    public let summary: String

    public init(
        displayName: String,
        moduleName: String,
        bundleIdentifier: String,
        summary: String
    ) {
        self.displayName = displayName
        self.moduleName = moduleName
        self.bundleIdentifier = bundleIdentifier
        self.summary = summary
    }

    public static let current = AppIdentity(
        displayName: "__DISPLAY_NAME_SWIFT__",
        moduleName: "__MODULE__",
        bundleIdentifier: "__BUNDLE_ID__",
        summary: "__DESCRIPTION_SWIFT__"
    )
}
