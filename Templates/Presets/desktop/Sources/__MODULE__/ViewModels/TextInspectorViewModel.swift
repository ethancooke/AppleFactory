import __MODULE__Core
import AppKit
import Observation

public enum InspectorState: Equatable, Sendable {
    case idle
    case running
    case completed(TextAnalysisResult)
    case canceled
    case failed(String)
}

@MainActor
@Observable
final class TextInspectorViewModel {
    var inputText: String {
        didSet {
            selection = []
            invalidateSource()
        }
    }
    private(set) var sourceRevision: UInt64 = 0
    private(set) var selection: [NSRange] = []
    @ObservationIgnored weak var textView: NSTextView?
    @ObservationIgnored var onSourceChange: (() -> Void)?
    private(set) var state: InspectorState
    private(set) var lastResult: TextAnalysisResult?
    private(set) var activeRequestID: UInt64 = 0

    private var currentTask: Task<Void, Never>?
    private let analyzer: any TextAnalyzing
    private let sampleTextLoader: () -> String?

    init(
        analyzer: any TextAnalyzing = LocalTextAnalyzer(),
        initialText: String = "",
        initialState: InspectorState = .idle,
        sampleTextLoader: @escaping () -> String? = { DesktopResourceGuide.loadSampleText() }
    ) {
        self.analyzer = analyzer
        self.inputText = initialText
        self.state = initialState
        self.sampleTextLoader = sampleTextLoader
        if case .completed(let result) = initialState {
            self.lastResult = result
        }
    }

    var configuration: TextAnalysisConfiguration {
        analyzer.configuration
    }

    var isRunning: Bool {
        state == .running
    }

    var hasNonBlankInput: Bool {
        inputText.contains { !$0.isWhitespace && !$0.isNewline }
    }

    var canAnalyze: Bool {
        hasNonBlankInput && !isRunning
    }

    var canCancel: Bool {
        isRunning
    }

    var canClear: Bool {
        !inputText.isEmpty || state != .idle || lastResult != nil
    }

    var displayedResult: TextAnalysisResult? {
        if case .completed(let result) = state {
            return result
        }
        return nil
    }

    @discardableResult
    func analyze() -> Task<Void, Never> {
        currentTask?.cancel()
        activeRequestID &+= 1
        let requestID = activeRequestID
        let textSnapshot = inputText
        let service = analyzer
        state = .running

        let task = Task { [weak self] in
            do {
                let result = try await service.analyze(textSnapshot)
                guard let self, self.activeRequestID == requestID else { return }
                if Task.isCancelled {
                    self.state = .canceled
                    self.currentTask = nil
                    return
                }
                self.lastResult = result
                self.state = .completed(result)
                self.currentTask = nil
            } catch is CancellationError {
                guard let self, self.activeRequestID == requestID else { return }
                self.state = .canceled
                self.currentTask = nil
            } catch {
                guard let self, self.activeRequestID == requestID else { return }
                if Task.isCancelled {
                    self.state = .canceled
                    self.currentTask = nil
                    return
                }
                self.state = .failed(Self.errorMessage(for: error))
                self.currentTask = nil
            }
        }

        currentTask = task
        return task
    }

    @discardableResult
    func retry() -> Task<Void, Never> {
        analyze()
    }

    func cancelAnalysis() {
        guard state == .running else { return }
        activeRequestID &+= 1
        currentTask?.cancel()
        currentTask = nil
        state = .canceled
    }

    func updateSelection(_ ranges: [NSRange]) {
        let next = ranges.count == 1 && ranges[0].length == 0 ? [] : ranges
        guard next != selection else { return }
        selection = next
        invalidateSource()
    }

    private var documentRange: NSRange {
        NSRange(location: 0, length: inputText.utf16.count)
    }

    private var targetRange: NSRange? {
        if selection.isEmpty { return documentRange }
        guard selection.count == 1, Range(selection[0], in: inputText) != nil else { return nil }
        return selection[0]
    }

    var targetText: String {
        if selection.isEmpty { return inputText }
        guard let range = targetRange, let indices = Range(range, in: inputText) else { return "" }
        return String(inputText[indices])
    }

    @discardableResult
    func replaceTarget(with replacement: String, at revision: UInt64) -> Bool {
        guard sourceRevision == revision, let range = targetRange else { return false }
        return replace(range, with: replacement)
    }

    @discardableResult
    private func replace(_ range: NSRange, with replacement: String) -> Bool {
        guard let indices = Range(range, in: inputText) else { return false }
        if let textView {
            guard let storage = textView.textStorage, !textView.hasMarkedText(),
                  textView.string.utf8.elementsEqual(inputText.utf8) else { return false }
            textView.breakUndoCoalescing()
            guard textView.shouldChangeText(in: range, replacementString: replacement) else { return false }
            storage.replaceCharacters(in: range, with: replacement)
            textView.setSelectedRange(NSRange(location: range.location + replacement.utf16.count, length: 0))
            textView.didChangeText()
            textView.breakUndoCoalescing()
        } else {
            inputText.replaceSubrange(indices, with: replacement)
        }
        return true
    }

    func clear() {
        replace(documentRange, with: "")
    }

    func loadSampleText() {
        guard let sample = sampleTextLoader() else {
            invalidateSource()
            let fallback = "The bundled sample text could not be loaded."
            let message = InspectorResources.localizedString(
                "inspector.error.sampleUnavailable",
                defaultValue: fallback
            )
            state = .failed(message)
            return
        }

        replace(documentRange, with: sample)
    }

    func onWindowDisappear() {
        let wasRunning = isRunning
        invalidateSource()
        if wasRunning { state = .canceled }
    }

    private func invalidateSource() {
        sourceRevision &+= 1
        activeRequestID &+= 1
        currentTask?.cancel()
        currentTask = nil
        lastResult = nil
        state = .idle
        let notify = onSourceChange
        onSourceChange = nil
        notify?()
    }

    private static func errorMessage(for error: any Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription,
           !description.isEmpty {
            return description
        }

        if let analysisError = error as? TextAnalysisError {
            switch analysisError {
            case .emptyInput:
                return "Enter some text before running analysis."
            case .inputTooLarge(let characterCount, let limit):
                return "Input has \(characterCount.formatted()) characters, exceeding the limit of \(limit.formatted())."
            case .invalidConfiguration(let detail):
                return "Invalid analysis configuration: \(detail)"
            }
        }

        return error.localizedDescription
    }
}
