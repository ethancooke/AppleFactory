import AppKit
import __MODULE__Core

final class AppDelegate: NSObject, NSApplicationDelegate {
    let lifecyclePolicy: AppLifecyclePolicy

    override convenience init() {
        self.init(
            lifecyclePolicy: .menuBar(
                isPackagedApp: AppResourceBundle.isPackagedApp()
            )
        )
    }

    init(lifecyclePolicy: AppLifecyclePolicy) {
        self.lifecyclePolicy = lifecyclePolicy
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if lifecyclePolicy.shouldSetAccessoryActivationOnLaunch {
            NSApp.setActivationPolicy(.accessory)
        } else if lifecyclePolicy.shouldForceRegularActivationOnLaunch {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        lifecyclePolicy.terminateAfterLastWindowClosed
    }
}
