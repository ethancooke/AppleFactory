import __MODULE__Core
import Foundation
import Observation

@MainActor
@Observable
final class SummarizationViewModel {
    enum ApplyMode: Sendable, Equatable {
        case prependSummary
        case replaceWithSummary
    }

    enum State: Sendable, Equatable {
        case idle
        case running
        case proposed(SummaryProposal)
        case canceled
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var availability: SummarizationAvailability
    private(set) var activeRequestID: UInt64 = 0

    private var currentTask: Task<Void, Never>?
    private let summarizer: any TextSummarizing
    private weak var sourceEditor: TextInspectorViewModel?
    private var sourceRevision: UInt64?
    private var sourceText: String?

    init(
        summarizer: any TextSummarizing = FoundationModelsSummarizer(),
        locale: Locale = .current
    ) {
        self.summarizer = summarizer
        self.availability = summarizer.checkAvailability(for: locale)
    }

    var configuration: SummarizationConfiguration {
        summarizer.configuration
    }

    var isRunning: Bool {
        state == .running
    }

    var isAvailable: Bool {
        availability.isAvailable
    }

    var proposedSummary: SummaryProposal? {
        if case .proposed(let proposal) = state {
            return proposal
        }
        return nil
    }

    func canSummarize(text: String) -> Bool {
        !isRunning
            && availability.isAvailable
            && text.contains(where: { !$0.isWhitespace && !$0.isNewline })
    }

    func refreshAvailability(for locale: Locale = .current) {
        availability = summarizer.checkAvailability(for: locale)
    }

    @discardableResult
    func summarize(editor: TextInspectorViewModel, locale: Locale = .current) -> Task<Void, Never> {
        summarize(text: editor.targetText, locale: locale, editor: editor)
    }

    @discardableResult
    func summarize(text: String, locale: Locale = .current) -> Task<Void, Never> {
        summarize(text: text, locale: locale, editor: nil)
    }

    private func summarize(
        text: String, locale: Locale, editor: TextInspectorViewModel?
    ) -> Task<Void, Never> {
        reset()
        let requestID = activeRequestID

        let currentAvailability = summarizer.checkAvailability(for: locale)
        availability = currentAvailability

        do {
            _ = try summarizer.configuration.validateInput(text)
        } catch let error as SummarizationError {
            state = .failed(Self.sanitizedErrorMessage(for: error))
            return Task {}
        } catch {
            state = .failed(Self.sanitizedErrorMessage(for: error))
            return Task {}
        }

        guard currentAvailability.isAvailable else {
            state = .failed(currentAvailability.userMessage)
            return Task {}
        }

        sourceEditor = editor
        sourceRevision = editor?.sourceRevision
        sourceText = text
        editor?.onSourceChange = { [weak self] in
            guard let self, self.activeRequestID == requestID else { return }
            self.reset()
        }

        let service = summarizer
        let inputSnapshot = text
        let sourceCharacterCount = text.count
        state = .running

        let task = Task { [weak self] in
            do {
                let rawProposal = try await service.summarize(inputSnapshot, locale: locale)
                guard let self, self.activeRequestID == requestID else { return }
                if Task.isCancelled {
                    self.reset(to: .canceled)
                    return
                }

                let validatedProposal = try service.configuration.makeProposal(
                    from: rawProposal.summaryText,
                    sourceCharacterCount: rawProposal.sourceCharacterCount > 0
                        ? rawProposal.sourceCharacterCount
                        : sourceCharacterCount,
                    previouslyTruncated: rawProposal.truncatedOutput
                )
                self.state = .proposed(validatedProposal)
                self.currentTask = nil
            } catch is CancellationError {
                guard let self, self.activeRequestID == requestID else { return }
                self.reset(to: .canceled)
            } catch {
                guard let self, self.activeRequestID == requestID else { return }
                if Task.isCancelled {
                    self.reset(to: .canceled)
                    return
                }
                self.reset(to: .failed(Self.sanitizedErrorMessage(for: error)))
            }
        }

        currentTask = task
        return task
    }

    @discardableResult
    func applyProposal(to editor: TextInspectorViewModel, mode: ApplyMode) -> Bool {
        guard sourceEditor === editor, let revision = sourceRevision,
              let replacement = replacement(for: editor.targetText, mode: mode),
              editor.replaceTarget(with: replacement, at: revision) else { return false }
        return true
    }

    @discardableResult
    func applyProposal(to target: inout String, mode: ApplyMode) -> Bool {
        guard sourceRevision == nil, let replacement = replacement(for: target, mode: mode) else {
            return false
        }
        target = replacement
        reset()
        return true
    }

    private func replacement(for target: String, mode: ApplyMode) -> String? {
        guard case .proposed(let proposal) = state,
              let sourceText, target.utf8.elementsEqual(sourceText.utf8) else { return nil }
        switch mode {
        case .prependSummary:
            return "Summary:\n\(proposal.summaryText)\n\n\(target)"
        case .replaceWithSummary:
            return proposal.summaryText
        }
    }

    func dismissProposal() {
        if case .proposed = state { reset() }
    }

    func cancel() {
        guard isRunning else { return }
        reset(to: .canceled)
    }

    func onDisappear() {
        reset(to: isRunning ? .canceled : .idle)
    }

    private func reset(to nextState: State = .idle) {
        activeRequestID &+= 1
        currentTask?.cancel()
        currentTask = nil
        sourceEditor = nil
        sourceRevision = nil
        sourceText = nil
        state = nextState
    }

    private static func sanitizedErrorMessage(for error: any Error) -> String {
        if let summarizationError = error as? SummarizationError,
           let description = summarizationError.errorDescription,
           !description.isEmpty {
            return description
        }
        return "On-device summarization could not be completed. Your text was not modified."
    }
}
