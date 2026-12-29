import AppKit
import Foundation
import Observation
import __MODULE__Core

@MainActor
@Observable
final class MenuBarViewModel {
    let identity: AppIdentity
    let maxCharacterCount: Int

    private(set) var text: String
    private(set) var metrics: QuickScratchpadMetrics
    private(set) var wasTruncated: Bool
    var statusLabelStyle: MenuBarStatusLabelStyle

    @ObservationIgnored
    private let quitAction: @MainActor () -> Void

    init(
        identity: AppIdentity = .current,
        initialText: String = "",
        statusLabelStyle: MenuBarStatusLabelStyle = .iconOnly,
        maxCharacterCount: Int = QuickScratchpadModel.maxCharacterCount,
        quitAction: @escaping @MainActor () -> Void = { NSApplication.shared.terminate(nil) }
    ) {
        self.identity = identity
        self.maxCharacterCount = max(0, maxCharacterCount)
        self.statusLabelStyle = statusLabelStyle
        self.quitAction = quitAction

        let clamped = QuickScratchpadModel.clamp(initialText, maxCharacters: self.maxCharacterCount)
        self.text = clamped.text
        self.wasTruncated = clamped.wasTruncated
        self.metrics = QuickScratchpadModel.metrics(for: clamped.text)
    }

    var canClear: Bool {
        !text.isEmpty
    }

    var statusLabelText: String? {
        QuickScratchpadModel.statusTitle(for: metrics, style: statusLabelStyle)
    }

    var statusAccessibilityLabel: String {
        if metrics.wordCount == 0 {
            return identity.displayName
        }
        let unit = metrics.wordCount == 1 ? "word" : "words"
        return "\(identity.displayName), \(metrics.wordCount) \(unit)"
    }

    func updateText(_ newValue: String) {
        let clamped = QuickScratchpadModel.clamp(newValue, maxCharacters: maxCharacterCount)
        text = clamped.text
        wasTruncated = clamped.wasTruncated
        metrics = QuickScratchpadModel.metrics(for: clamped.text)
    }

    func applyTransform(_ transform: ScratchpadTransform) {
        let transformed = QuickScratchpadModel.apply(transform, to: text)
        updateText(transformed)
    }

    func clear() {
        text = ""
        wasTruncated = false
        metrics = .empty
    }

    func quit() {
        quitAction()
    }
}
