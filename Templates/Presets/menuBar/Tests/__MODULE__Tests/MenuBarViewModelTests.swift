import Testing
import __MODULE__Core

@testable import __MODULE__

@Suite("MenuBarViewModel")
@MainActor
struct MenuBarViewModelTests {

    @Test("Starts empty with configured identity and icon-only status label")
    func initialState() {
        let viewModel = MenuBarViewModel(quitAction: {})
        #expect(viewModel.identity == AppIdentity.current)
        #expect(viewModel.text.isEmpty)
        #expect(viewModel.metrics == .empty)
        #expect(!viewModel.canClear)
        #expect(!viewModel.wasTruncated)
        #expect(viewModel.statusLabelStyle == .iconOnly)
        #expect(viewModel.statusLabelText == nil)
        #expect(viewModel.statusAccessibilityLabel == "__DISPLAY_NAME_SWIFT__")
    }

    @Test("Updating text recomputes metrics, status badge, and VoiceOver label")
    func updatesMetricsAndStatusLabel() {
        let viewModel = MenuBarViewModel(
            statusLabelStyle: .iconAndWordCount,
            quitAction: {}
        )

        viewModel.updateText("Quick note")
        #expect(viewModel.canClear)
        #expect(viewModel.metrics.wordCount == 2)
        #expect(viewModel.metrics.characterCount == 10)
        #expect(viewModel.metrics.lineCount == 1)
        #expect(viewModel.statusLabelText == "2")
        #expect(viewModel.statusAccessibilityLabel == "__DISPLAY_NAME_SWIFT__, 2 words")

        viewModel.updateText("Solo")
        #expect(viewModel.statusLabelText == "1")
        #expect(viewModel.statusAccessibilityLabel == "__DISPLAY_NAME_SWIFT__, 1 word")

        viewModel.statusLabelStyle = .iconOnly
        #expect(viewModel.statusLabelText == nil)
    }

    @Test("Clamps oversized text and resets truncation on clear")
    func clampsOversizedInput() {
        let viewModel = MenuBarViewModel(maxCharacterCount: 5, quitAction: {})
        viewModel.updateText("123456789")

        #expect(viewModel.text == "12345")
        #expect(viewModel.wasTruncated)
        #expect(viewModel.metrics.characterCount == 5)

        viewModel.clear()
        #expect(viewModel.text.isEmpty)
        #expect(!viewModel.wasTruncated)
        #expect(viewModel.metrics == .empty)
    }

    @Test("Applies transforms deterministically")
    func appliesTransforms() {
        let viewModel = MenuBarViewModel(initialText: "  hello   world  ", quitAction: {})
        viewModel.applyTransform(.trimWhitespace)
        #expect(viewModel.text == "hello world")

        viewModel.applyTransform(.uppercase)
        #expect(viewModel.text == "HELLO WORLD")

        viewModel.applyTransform(.lowercase)
        #expect(viewModel.text == "hello world")
    }

    @Test("Quit invokes injected termination closure")
    func quitInvokesInjectedAction() {
        var didQuit = false
        let viewModel = MenuBarViewModel(quitAction: {
            didQuit = true
        })

        viewModel.quit()
        #expect(didQuit)
    }

    @Test("AppDelegate adopts menu bar lifecycle policy")
    func appDelegateLifecyclePolicy() {
        let delegate = AppDelegate(lifecyclePolicy: .menuBar(isPackagedApp: true))
        #expect(delegate.lifecyclePolicy.presentation == .menuBarAccessory)
        #expect(delegate.lifecyclePolicy.shouldSetAccessoryActivationOnLaunch)
        #expect(!delegate.lifecyclePolicy.shouldForceRegularActivationOnLaunch)
        #expect(!delegate.lifecyclePolicy.terminateAfterLastWindowClosed)
    }
}
