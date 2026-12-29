import __MODULE__Core
import Foundation
import SwiftUI
import Testing

@testable import __MODULE__

@Suite("OnDeviceSummarization")
@MainActor
struct SummarizationTests {

    private static let sampleText = """
        Local text analysis computes word counts, reading time, and repeated words offline. \
        On-device summarization is optional and never leaves this Mac.
        """

    private static let proposalA = SummaryProposal(
        summaryText: "Local analysis runs offline and summarization stays on-device.",
        sourceCharacterCount: 145,
        truncatedOutput: false
    )

    private static let proposalB = SummaryProposal(
        summaryText: "Updated local summary draft ready for explicit review.",
        sourceCharacterCount: 145,
        truncatedOutput: false
    )

    private struct SensitiveDummyError: Error, LocalizedError {
        let leakedUserText: String
        var errorDescription: String? {
            "Internal failure while processing: \(leakedUserText)"
        }
    }

    @Test("Success produces a reviewable proposal without mutating input until explicit apply")
    func successProducesReviewableProposalWithoutMutatingInput() async {
        let fake = FakeTextSummarizer()
        let viewModel = SummarizationViewModel(summarizer: fake, locale: Locale(identifier: "en_US"))
        var editorText = Self.sampleText

        #expect(viewModel.state == .idle)
        #expect(viewModel.isAvailable)
        #expect(viewModel.canSummarize(text: editorText))

        let task = viewModel.summarize(text: editorText, locale: Locale(identifier: "en_US"))
        await fake.waitForRequest(index: 0)

        #expect(viewModel.state == .running)
        #expect(viewModel.isRunning)
        #expect(await fake.request(at: 0)?.text == editorText)
        #expect(await fake.request(at: 0)?.localeIdentifier == "en_US")

        await fake.resume(requestIndex: 0, with: .success(Self.proposalA))
        await task.value

        #expect(viewModel.state == .proposed(Self.proposalA))
        #expect(viewModel.proposedSummary == Self.proposalA)
        #expect(editorText == Self.sampleText)

        let applied = viewModel.applyProposal(to: &editorText, mode: .prependSummary)
        #expect(applied)
        #expect(viewModel.state == .idle)
        #expect(editorText.hasPrefix("Summary:\n\(Self.proposalA.summaryText)\n\n"))
        #expect(editorText.hasSuffix(Self.sampleText))
    }

    @Test(
        "Unavailable states explain limitation concisely, note offline analysis works, and never invoke provider",
        arguments: [
            SummarizationAvailability.unsupportedOS,
            SummarizationAvailability.appleIntelligenceNotEnabled,
            SummarizationAvailability.modelNotReady,
            SummarizationAvailability.deviceNotEligible,
        ]
    )
    func unavailableStatesNeverInvokeProvider(availability: SummarizationAvailability) async {
        let fake = FakeTextSummarizer(availability: availability)
        let viewModel = SummarizationViewModel(summarizer: fake, locale: Locale(identifier: "en_US"))

        #expect(!viewModel.isAvailable)
        #expect(viewModel.availability == availability)
        #expect(!viewModel.canSummarize(text: Self.sampleText))
        #expect(availability.userMessage.localizedCaseInsensitiveContains("offline"))

        let task = viewModel.summarize(text: Self.sampleText, locale: Locale(identifier: "en_US"))
        await task.value

        #expect(await fake.requestCount == 0)
        #expect(viewModel.state == .failed(availability.userMessage))
    }

    @Test("Unsupported language reports locale, notes offline analysis works, and never invokes provider")
    func unsupportedLanguageNeverInvokesProvider() async {
        let unsupportedLocale = Locale(identifier: "xx_ZZ")
        let fake = FakeTextSummarizer(
            availabilityResolver: { locale in
                if locale.identifier == "en_US" {
                    return .available
                }
                return .unsupportedLanguage(localeIdentifier: locale.identifier)
            }
        )
        let viewModel = SummarizationViewModel(summarizer: fake, locale: Locale(identifier: "en_US"))
        #expect(viewModel.isAvailable)

        let task = viewModel.summarize(text: Self.sampleText, locale: unsupportedLocale)
        await task.value

        let expectedAvailability = SummarizationAvailability.unsupportedLanguage(
            localeIdentifier: unsupportedLocale.identifier
        )
        #expect(viewModel.availability == expectedAvailability)
        #expect(expectedAvailability.userMessage.contains(unsupportedLocale.identifier))
        #expect(expectedAvailability.userMessage.localizedCaseInsensitiveContains("offline"))
        #expect(await fake.requestCount == 0)
        #expect(viewModel.state == .failed(expectedAvailability.userMessage))
    }

    @Test("Explicit cancellation transitions cleanly to canceled without modifying text")
    func explicitCancellationTransitionsToCanceled() async {
        let fake = FakeTextSummarizer()
        let viewModel = SummarizationViewModel(summarizer: fake, locale: Locale(identifier: "en_US"))

        let task = viewModel.summarize(text: Self.sampleText, locale: Locale(identifier: "en_US"))
        await fake.waitForRequest(index: 0)
        #expect(viewModel.state == .running)

        viewModel.cancel()
        await fake.waitForCancellation(requestIndex: 0)
        await task.value

        #expect(viewModel.state == .canceled)
        #expect(!viewModel.isRunning)
    }

    @Test("Window disappear cancels active summarization cleanly")
    func onDisappearCancelsActiveWork() async {
        let fake = FakeTextSummarizer()
        let viewModel = SummarizationViewModel(summarizer: fake, locale: Locale(identifier: "en_US"))

        let task = viewModel.summarize(text: Self.sampleText, locale: Locale(identifier: "en_US"))
        await fake.waitForRequest(index: 0)

        viewModel.onDisappear()
        await fake.waitForCancellation(requestIndex: 0)
        await task.value

        #expect(viewModel.state == .canceled)
        #expect(!viewModel.isRunning)
    }

    @Test("Stale result finishing after a newer request cannot overwrite newer proposal")
    func staleResultDoesNotOverwriteNewerProposal() async {
        let fake = FakeTextSummarizer(ignoreCancellation: true)
        let viewModel = SummarizationViewModel(summarizer: fake, locale: Locale(identifier: "en_US"))

        let firstTask = viewModel.summarize(text: "First request draft text for summarization.", locale: Locale(identifier: "en_US"))
        await fake.waitForRequest(index: 0)

        let secondTask = viewModel.summarize(text: "Second request draft text for summarization.", locale: Locale(identifier: "en_US"))
        await fake.waitForRequest(index: 1)
        await fake.waitForCancellation(requestIndex: 0)

        await fake.resume(requestIndex: 1, with: .success(Self.proposalB))
        await secondTask.value
        #expect(viewModel.state == .proposed(Self.proposalB))

        await fake.resume(requestIndex: 0, with: .success(Self.proposalA))
        await firstTask.value

        #expect(viewModel.state == .proposed(Self.proposalB))
        #expect(viewModel.proposedSummary == Self.proposalB)
    }

    @Test("Stale error finishing after a newer request cannot overwrite newer proposal")
    func staleErrorDoesNotOverwriteNewerProposal() async {
        let fake = FakeTextSummarizer(ignoreCancellation: true)
        let viewModel = SummarizationViewModel(summarizer: fake, locale: Locale(identifier: "en_US"))

        let firstTask = viewModel.summarize(text: "First request draft text for summarization.", locale: Locale(identifier: "en_US"))
        await fake.waitForRequest(index: 0)

        let secondTask = viewModel.summarize(text: "Second request draft text for summarization.", locale: Locale(identifier: "en_US"))
        await fake.waitForRequest(index: 1)
        await fake.waitForCancellation(requestIndex: 0)

        await fake.resume(requestIndex: 1, with: .success(Self.proposalB))
        await secondTask.value
        #expect(viewModel.state == .proposed(Self.proposalB))

        await fake.resume(
            requestIndex: 0,
            with: .failure(SummarizationError.generationFailed("Stale provider failure"))
        )
        await firstTask.value

        #expect(viewModel.state == .proposed(Self.proposalB))
        #expect(viewModel.proposedSummary == Self.proposalB)
    }

    @Test("Oversized input fails before calling provider and preserves input")
    func oversizedInputFailsWithoutCallingProvider() async {
        let config = SummarizationConfiguration(maximumInputCharacters: 25)
        let fake = FakeTextSummarizer(configuration: config)
        let viewModel = SummarizationViewModel(summarizer: fake, locale: Locale(identifier: "en_US"))
        let oversized = String(repeating: "x", count: 40)

        let task = viewModel.summarize(text: oversized, locale: Locale(identifier: "en_US"))
        await task.value

        #expect(await fake.requestCount == 0)
        if case .failed(let message) = viewModel.state {
            #expect(message.contains("40"))
            #expect(message.contains("25"))
            #expect(!message.contains(oversized))
        } else {
            Issue.record("Expected failed state for oversized input, got \(viewModel.state)")
        }
    }

    @Test("Empty and whitespace-only inputs fail before calling provider")
    func emptyInputFailsWithoutCallingProvider() async {
        let fake = FakeTextSummarizer()
        let viewModel = SummarizationViewModel(summarizer: fake, locale: Locale(identifier: "en_US"))

        for blank in ["", "   \n\t  "] {
            let task = viewModel.summarize(text: blank, locale: Locale(identifier: "en_US"))
            await task.value

            #expect(await fake.requestCount == 0)
            #expect(viewModel.state == .failed(SummarizationError.emptyInput.errorDescription ?? ""))
        }
    }

    @Test(
        "Empty, whitespace-only, or unusable provider responses transition to failed",
        arguments: ["", "   \n\t  ", "--- !!! ..."]
    )
    func emptyOrUnusableModelResponseFails(rawResponse: String) async {
        let fake = FakeTextSummarizer()
        let viewModel = SummarizationViewModel(summarizer: fake, locale: Locale(identifier: "en_US"))

        let task = viewModel.summarize(text: Self.sampleText, locale: Locale(identifier: "en_US"))
        await fake.waitForRequest(index: 0)
        await fake.resume(
            requestIndex: 0,
            with: .success(SummaryProposal(summaryText: rawResponse, sourceCharacterCount: Self.sampleText.count))
        )
        await task.value

        if case .failed(let message) = viewModel.state {
            #expect(!message.isEmpty)
        } else {
            Issue.record("Expected failed state for raw response '\(rawResponse)', got \(viewModel.state)")
        }
    }

    @Test("Provider failures surface sanitized messages and never echo raw user input")
    func providerFailureIsSanitized() async {
        let fake = FakeTextSummarizer()
        let viewModel = SummarizationViewModel(summarizer: fake, locale: Locale(identifier: "en_US"))
        let secretNote = "CONFIDENTIAL-USER-TEXT-98765"

        let typedTask = viewModel.summarize(text: secretNote, locale: Locale(identifier: "en_US"))
        await fake.waitForRequest(index: 0)
        await fake.resume(
            requestIndex: 0,
            with: .failure(SummarizationError.generationFailed("The on-device model is busy."))
        )
        await typedTask.value

        #expect(viewModel.state == .failed("The on-device model is busy."))

        let unknownTask = viewModel.summarize(text: secretNote, locale: Locale(identifier: "en_US"))
        await fake.waitForRequest(index: 1)
        await fake.resume(
            requestIndex: 1,
            with: .failure(SensitiveDummyError(leakedUserText: secretNote))
        )
        await unknownTask.value

        if case .failed(let message) = viewModel.state {
            #expect(!message.isEmpty)
            #expect(!message.contains(secretNote))
        } else {
            Issue.record("Expected failed state for provider failure, got \(viewModel.state)")
        }
    }

    @Test("A stale draft cannot overwrite an equal-length edit")
    func staleApplyIsRejected() async {
        let fake = FakeTextSummarizer(ignoreCancellation: true)
        let model = SummarizationViewModel(summarizer: fake)
        var target = "Source A"
        let task = model.summarize(text: target)
        await fake.waitForRequest(index: 0)
        target = "Source B"
        await fake.resume(requestIndex: 0, with: .success(Self.proposalA))
        await task.value
        #expect(!model.applyProposal(to: &target, mode: .replaceWithSummary))
        #expect(target == "Source B")
    }

    @Test("Late success and failure cannot revive drafts after source changes")
    func sourceChangeCancelsRequests() async {
        let fake = FakeTextSummarizer(ignoreCancellation: true)
        let model = SummarizationViewModel(summarizer: fake)
        let editor = TextInspectorViewModel(initialText: "first body")
        let first = model.summarize(editor: editor)
        await fake.waitForRequest(index: 0)
        editor.inputText = "other body"
        await fake.waitForCancellation(requestIndex: 0)
        await fake.resume(requestIndex: 0, with: .success(Self.proposalA))
        await first.value
        #expect(model.state == .idle)
        #expect(!model.applyProposal(to: editor, mode: .replaceWithSummary))
        #expect(editor.inputText == "other body")

        let second = model.summarize(editor: editor)
        await fake.waitForRequest(index: 1)
        editor.updateSelection([NSRange(location: 0, length: 5)])
        await fake.waitForCancellation(requestIndex: 1)
        await fake.resume(requestIndex: 1, with: .failure(SummarizationError.emptyInput))
        await second.value
        #expect(model.state == .idle)
    }

    @Test("Only the selected passage is submitted and replaced in its original window")
    func selectionScopeAndWindowIsolation() async {
        let fake = FakeTextSummarizer()
        let model = SummarizationViewModel(summarizer: fake)
        let prefix = "Private \u{1F4C4} "
        let suffix = " private suffix"
        let text = prefix + Self.sampleText + suffix
        let editor = TextInspectorViewModel(initialText: text)
        let other = TextInspectorViewModel(initialText: text)
        let range = NSRange(location: prefix.utf16.count, length: Self.sampleText.utf16.count)
        editor.updateSelection([range])
        other.updateSelection([range])
        let task = model.summarize(editor: editor)
        await fake.waitForRequest(index: 0)
        #expect(await fake.request(at: 0)?.text == Self.sampleText)
        await fake.resume(requestIndex: 0, with: .success(Self.proposalA))
        await task.value
        #expect(!model.applyProposal(to: other, mode: .replaceWithSummary))
        #expect(other.inputText == text)
        other.clear()
        #expect(model.applyProposal(to: editor, mode: .replaceWithSummary))
        #expect(editor.inputText == prefix + Self.proposalA.summaryText + suffix)
    }

    @Test("Edits, selection moves, sample, clear and close discard an already reviewed draft")
    func completedDraftInvalidation() async {
        let fake = FakeTextSummarizer()
        let model = SummarizationViewModel(summarizer: fake)
        let original = "same same"
        let editor = TextInspectorViewModel(initialText: original, sampleTextLoader: { original })
        let changes: [() -> Void] = [
            { editor.inputText = "edit same" },
            { editor.updateSelection([NSRange(location: 5, length: 4)]) },
            { editor.loadSampleText() },
            { editor.clear() },
            { editor.onWindowDisappear() },
        ]
        for (index, change) in changes.enumerated() {
            editor.inputText = original
            editor.updateSelection([NSRange(location: 0, length: 4)])
            let task = model.summarize(editor: editor)
            await fake.waitForRequest(index: index)
            await fake.resume(requestIndex: index, with: .success(Self.proposalA))
            await task.value
            #expect(model.proposedSummary != nil)
            change()
            let edited = editor.inputText
            #expect(model.state == .idle)
            #expect(!model.applyProposal(to: editor, mode: .prependSummary))
            #expect(editor.inputText == edited)
        }
    }

    @Test("Blank, invalid and multiple selections never fall back to full input")
    func ambiguousSelectionIsRejected() async {
        let fake = FakeTextSummarizer()
        let model = SummarizationViewModel(summarizer: fake)
        let editor = TextInspectorViewModel(initialText: "a b")
        let first = NSRange(location: 0, length: 1)
        for ranges in [[NSRange(location: 1, length: 1)], [NSRange(location: 20, length: 1)],
                       [first, NSRange(location: 2, length: 1)]] {
            editor.updateSelection(ranges)
            #expect(!model.canSummarize(text: editor.targetText))
            await model.summarize(editor: editor).value
        }
        #expect(await fake.requestCount == 0)
    }

    @Test("Reviewable apply supports prepend, replace, dismiss, and rejects apply when idle")
    func reviewableApplyModesAndDismiss() async {
        let fake = FakeTextSummarizer()
        let viewModel = SummarizationViewModel(summarizer: fake, locale: Locale(identifier: "en_US"))

        var target = "Original body."
        #expect(!viewModel.applyProposal(to: &target, mode: .replaceWithSummary))
        #expect(target == "Original body.")

        // Prepend
        let first = viewModel.summarize(text: target, locale: Locale(identifier: "en_US"))
        await fake.waitForRequest(index: 0)
        await fake.resume(requestIndex: 0, with: .success(Self.proposalA))
        await first.value

        #expect(viewModel.applyProposal(to: &target, mode: .prependSummary))
        #expect(target == "Summary:\n\(Self.proposalA.summaryText)\n\nOriginal body.")
        #expect(viewModel.state == .idle)

        // Replace
        let second = viewModel.summarize(text: target, locale: Locale(identifier: "en_US"))
        await fake.waitForRequest(index: 1)
        await fake.resume(requestIndex: 1, with: .success(Self.proposalB))
        await second.value

        #expect(viewModel.applyProposal(to: &target, mode: .replaceWithSummary))
        #expect(target == Self.proposalB.summaryText)
        #expect(viewModel.state == .idle)

        // Dismiss leaves target untouched
        let unchangedBeforeDismiss = target
        let third = viewModel.summarize(text: target, locale: Locale(identifier: "en_US"))
        await fake.waitForRequest(index: 2)
        await fake.resume(requestIndex: 2, with: .success(Self.proposalA))
        await third.value

        viewModel.dismissProposal()
        #expect(viewModel.state == .idle)
        #expect(target == unchangedBeforeDismiss)
    }

    @Test("Output bounding trims long provider responses and sets truncatedOutput")
    func outputBoundingTrimsLongSummary() async {
        let config = SummarizationConfiguration(maximumOutputCharacters: 40)
        let fake = FakeTextSummarizer(configuration: config)
        let viewModel = SummarizationViewModel(summarizer: fake, locale: Locale(identifier: "en_US"))
        let longResponse = "This is a deliberately verbose model response that exceeds the forty character maximum output limit."

        let task = viewModel.summarize(text: Self.sampleText, locale: Locale(identifier: "en_US"))
        await fake.waitForRequest(index: 0)
        await fake.resume(
            requestIndex: 0,
            with: .success(SummaryProposal(summaryText: longResponse, sourceCharacterCount: Self.sampleText.count))
        )
        await task.value

        if case .proposed(let proposal) = viewModel.state {
            #expect(proposal.truncatedOutput)
            #expect(proposal.summaryText.count <= 40)
            #expect(proposal.summaryText.hasSuffix("..."))
        } else {
            Issue.record("Expected proposed state with bounded output, got \(viewModel.state)")
        }
    }

    @Test("FoundationModelsSummarizer initializes lazily and enforces input bounds without invoking live model")
    func foundationModelsSummarizerLazyInitAndBoundsCheck() async {
        let summarizer = FoundationModelsSummarizer(
            configuration: SummarizationConfiguration(
                maximumInputCharacters: 32,
                maximumOutputCharacters: 20,
                minimumInputCharacters: 10
            )
        )

        #expect(summarizer.configuration.maximumInputCharacters == 32)
        #expect(summarizer.configuration.maximumOutputCharacters == 20)
        #expect(summarizer.configuration.minimumInputCharacters == 10)

        await #expect(throws: SummarizationError.emptyInput) {
            _ = try await summarizer.summarize("   \n\t ", locale: Locale(identifier: "en_US"))
        }

        let oversized = String(repeating: "a", count: 48)
        await #expect(throws: SummarizationError.inputTooLarge(characterCount: 48, limit: 32)) {
            _ = try await summarizer.summarize(oversized, locale: Locale(identifier: "en_US"))
        }
    }

    @Test("Default inspector extension override wires SummarizationInspectorExtension into ContentView")
    func defaultInspectorExtensionWiresIntoContentView() {
        let defaultExtension: SummarizationInspectorExtension = makeDefaultInspectorExtension()
        #expect(defaultExtension.title == "On-Device Summarization")

        let fakeSummarizer = FakeTextSummarizer()
        let inspectorViewModel = TextInspectorViewModel(analyzer: FakeTextAnalyzer())
        let injectedExtension = SummarizationInspectorExtension(summarizer: fakeSummarizer)
        let contentView = ContentView(viewModel: inspectorViewModel, actionExtension: injectedExtension)
        let scene = InspectorWindowScene(analyzer: FakeTextAnalyzer(), actionExtension: injectedExtension)

        _ = contentView.body
        _ = scene.body
    }
}
