import AppKit
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {
    static let terminatesAfterLastWindowClosed = false

    static func shouldForceForegroundActivation(bundleURL: URL) -> Bool {
        bundleURL.pathExtension.lowercased() != "app"
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Bare `swift run` executables lack a .app bundle, so macOS defaults them to a background
        // activation policy. Only apply the regular-activation workaround outside a .app bundle.
        if Self.shouldForceForegroundActivation(bundleURL: Bundle.main.bundleURL) {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        Self.terminatesAfterLastWindowClosed
    }
}
