import Testing

@testable import __MODULE__Core

@Suite("AppLifecyclePolicy")
struct AppLifecyclePolicyTests {

    @Test("Minimal preset forces regular activation only for bare SwiftPM execution")
    func minimalPolicy() {
        let bare = AppLifecyclePolicy.minimal(isPackagedApp: false)
        #expect(bare.presentation == .standardWindow)
        #expect(bare.terminateAfterLastWindowClosed)
        #expect(!bare.isPackagedApp)
        #expect(bare.shouldForceRegularActivationOnLaunch)
        #expect(!bare.shouldSetAccessoryActivationOnLaunch)
        #expect(!bare.shouldReopenWindowWhenNoVisibleWindows)

        let packaged = AppLifecyclePolicy.minimal(isPackagedApp: true)
        #expect(packaged.presentation == .standardWindow)
        #expect(packaged.terminateAfterLastWindowClosed)
        #expect(packaged.isPackagedApp)
        #expect(!packaged.shouldForceRegularActivationOnLaunch)
        #expect(!packaged.shouldSetAccessoryActivationOnLaunch)
        #expect(!packaged.shouldReopenWindowWhenNoVisibleWindows)
    }

    @Test("Desktop preset keeps running after last window closes and reopens on Dock click")
    func desktopPolicy() {
        let bare = AppLifecyclePolicy.desktop(isPackagedApp: false)
        #expect(bare.presentation == .standardWindow)
        #expect(!bare.terminateAfterLastWindowClosed)
        #expect(bare.shouldForceRegularActivationOnLaunch)
        #expect(!bare.shouldSetAccessoryActivationOnLaunch)
        #expect(bare.shouldReopenWindowWhenNoVisibleWindows)

        let packaged = AppLifecyclePolicy.desktop(isPackagedApp: true)
        #expect(packaged.presentation == .standardWindow)
        #expect(!packaged.terminateAfterLastWindowClosed)
        #expect(!packaged.shouldForceRegularActivationOnLaunch)
        #expect(!packaged.shouldSetAccessoryActivationOnLaunch)
        #expect(packaged.shouldReopenWindowWhenNoVisibleWindows)
    }

    @Test("Menu bar preset uses accessory activation and never terminates when Settings closes")
    func menuBarPolicy() {
        let bare = AppLifecyclePolicy.menuBar(isPackagedApp: false)
        #expect(bare.presentation == .menuBarAccessory)
        #expect(!bare.terminateAfterLastWindowClosed)
        #expect(!bare.shouldForceRegularActivationOnLaunch)
        #expect(bare.shouldSetAccessoryActivationOnLaunch)
        #expect(!bare.shouldReopenWindowWhenNoVisibleWindows)

        let packaged = AppLifecyclePolicy.menuBar(isPackagedApp: true)
        #expect(packaged.presentation == .menuBarAccessory)
        #expect(!packaged.terminateAfterLastWindowClosed)
        #expect(!packaged.shouldForceRegularActivationOnLaunch)
        #expect(packaged.shouldSetAccessoryActivationOnLaunch)
        #expect(!packaged.shouldReopenWindowWhenNoVisibleWindows)
    }

    @Test("Lifecycle policies compare by value")
    func valueEquality() {
        #expect(AppLifecyclePolicy.menuBar(isPackagedApp: true) == AppLifecyclePolicy.menuBar(isPackagedApp: true))
        #expect(AppLifecyclePolicy.menuBar(isPackagedApp: true) != AppLifecyclePolicy.menuBar(isPackagedApp: false))
        #expect(AppLifecyclePolicy.minimal(isPackagedApp: true) != AppLifecyclePolicy.desktop(isPackagedApp: true))
    }
}
