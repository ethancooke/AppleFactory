import Testing

@testable import __MODULE__Core

@Suite("AppIdentity")
struct AppIdentityTests {

    @Test("Current identity matches generated configuration")
    func currentIdentityMatchesConfiguration() {
        let identity = AppIdentity.current
        #expect(identity.displayName == "__DISPLAY_NAME_SWIFT__")
        #expect(identity.moduleName == "__MODULE__")
        #expect(identity.bundleIdentifier == "__BUNDLE_ID__")
        #expect(identity.summary == "__DESCRIPTION_SWIFT__")
    }

    @Test("Identities compare by value")
    func valueEquality() {
        let first = AppIdentity(
            displayName: "Sample",
            moduleName: "Sample",
            bundleIdentifier: "dev.synthetic.Sample",
            summary: "Local sample."
        )
        let second = AppIdentity(
            displayName: "Sample",
            moduleName: "Sample",
            bundleIdentifier: "dev.synthetic.Sample",
            summary: "Local sample."
        )
        #expect(first == second)
    }
}
