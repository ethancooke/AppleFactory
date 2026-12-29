import __MODULE__Core
import Testing

@testable import __MODULE__

@Suite("__MODULE__App")
struct __MODULE__AppTests {

    @Test("Root view carries configured identity")
    func rootViewCarriesConfiguredIdentity() {
        let view = ContentView(identity: .current)
        #expect(view.identity.displayName == "__DISPLAY_NAME_SWIFT__")
        #expect(view.identity.moduleName == "__MODULE__")
        #expect(view.identity.bundleIdentifier == "__BUNDLE_ID__")
    }

    @Test("AppDelegate uses minimal lifecycle policy")
    func appDelegateUsesMinimalPolicy() {
        let packagedDelegate = AppDelegate(lifecyclePolicy: .minimal(isPackagedApp: true))
        #expect(!packagedDelegate.lifecyclePolicy.shouldForceRegularActivationOnLaunch)
        #expect(packagedDelegate.lifecyclePolicy.terminateAfterLastWindowClosed)

        let bareDelegate = AppDelegate(lifecyclePolicy: .minimal(isPackagedApp: false))
        #expect(bareDelegate.lifecyclePolicy.shouldForceRegularActivationOnLaunch)
        #expect(bareDelegate.lifecyclePolicy.terminateAfterLastWindowClosed)
    }
}
