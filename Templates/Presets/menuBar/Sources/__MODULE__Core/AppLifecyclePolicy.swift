import Foundation

public enum AppPresentationStyle: Sendable, Equatable {
    case standardWindow
    case menuBarAccessory
}

public struct AppLifecyclePolicy: Sendable, Equatable {
    public let presentation: AppPresentationStyle
    public let terminateAfterLastWindowClosed: Bool
    public let isPackagedApp: Bool

    public init(
        presentation: AppPresentationStyle,
        terminateAfterLastWindowClosed: Bool,
        isPackagedApp: Bool
    ) {
        self.presentation = presentation
        self.terminateAfterLastWindowClosed = terminateAfterLastWindowClosed
        self.isPackagedApp = isPackagedApp
    }

    // Bare SwiftPM executables (`swift run`) lack an Info.plist / .app bundle, so macOS does
    // not automatically promote standard window apps to `.regular` foreground activation.
    // Packaged `.app` bundles must not force activation policy overrides.
    public var shouldForceRegularActivationOnLaunch: Bool {
        presentation == .standardWindow && !isPackagedApp
    }

    // Menu bar utilities run as `.accessory` so they never show an unintended Dock icon,
    // reinforcing `LSUIElement = true` in Info.plist (especially during bare `swift run`).
    public var shouldSetAccessoryActivationOnLaunch: Bool {
        presentation == .menuBarAccessory
    }

    public var shouldReopenWindowWhenNoVisibleWindows: Bool {
        presentation == .standardWindow && !terminateAfterLastWindowClosed
    }

    public static func minimal(isPackagedApp: Bool) -> AppLifecyclePolicy {
        AppLifecyclePolicy(
            presentation: .standardWindow,
            terminateAfterLastWindowClosed: true,
            isPackagedApp: isPackagedApp
        )
    }

    public static func desktop(isPackagedApp: Bool) -> AppLifecyclePolicy {
        AppLifecyclePolicy(
            presentation: .standardWindow,
            terminateAfterLastWindowClosed: false,
            isPackagedApp: isPackagedApp
        )
    }

    public static func menuBar(isPackagedApp: Bool) -> AppLifecyclePolicy {
        AppLifecyclePolicy(
            presentation: .menuBarAccessory,
            terminateAfterLastWindowClosed: false,
            isPackagedApp: isPackagedApp
        )
    }
}
