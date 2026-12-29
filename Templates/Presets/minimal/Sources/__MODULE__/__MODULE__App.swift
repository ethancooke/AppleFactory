import __MODULE__Core
import SwiftUI

@main
struct __MODULE__App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup(AppIdentity.current.displayName) {
            ContentView(identity: .current)
        }
        .windowResizability(.contentMinSize)
    }
}
