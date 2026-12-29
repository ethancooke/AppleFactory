import __MODULE__Core
import AppIntents
import Foundation

public nonisolated enum AnalyzeTextIntentError: Error, Sendable, Equatable, LocalizedError, CustomLocalizedStringResourceConvertible {
    case emptyInput
    case inputTooLarge(characterCount: Int, limit: Int)
    case invalidConfiguration

    public var localizedStringResource: LocalizedStringResource {
        switch self {
        case .emptyInput:
            return "Provide non-empty text to analyze."
        case let .inputTooLarge(characterCount, limit):
            return "Text length (\(characterCount) characters) exceeds the \(limit)-character limit."
        case .invalidConfiguration:
            return "Text analysis could not run because the analyzer configuration is invalid."
        }
    }

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Provide non-empty text to analyze."
        case let .inputTooLarge(characterCount, limit):
            return "Text length (\(characterCount) characters) exceeds the \(limit)-character limit."
        case .invalidConfiguration:
            return "Text analysis could not run because the analyzer configuration is invalid."
        }
    }
}

public struct TextAnalysisIntentResult: TransientAppEntity, Sendable, Equatable {
    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Text Analysis Result")

    @Property(title: "Word Count")
    public var wordCount: Int

    @Property(title: "Character Count")
    public var characterCount: Int

    @Property(title: "Line Count")
    public var lineCount: Int

    @Property(title: "Estimated Reading Time (Seconds)")
    public var estimatedReadingTimeSeconds: Int

    @Property(title: "Estimated Reading Time")
    public var readingTimeSummary: String

    @Property(title: "Repeated Words")
    public var repeatedWords: [String]

    @Property(title: "Summary")
    public var summary: String

    public init() {
        self.wordCount = 0
        self.characterCount = 0
        self.lineCount = 0
        self.estimatedReadingTimeSeconds = 0
        self.readingTimeSummary = Self.formatReadingTime(seconds: 0)
        self.repeatedWords = []
        self.summary = ""
    }

    public init(analysis: TextAnalysisResult) {
        let readingTime = Self.formatReadingTime(seconds: analysis.estimatedReadingTimeSeconds)
        let formattedRepeated = analysis.repeatedWords.map { "\($0.word) (\($0.count))" }

        self.wordCount = analysis.wordCount
        self.characterCount = analysis.characterCount
        self.lineCount = analysis.lineCount
        self.estimatedReadingTimeSeconds = analysis.estimatedReadingTimeSeconds
        self.readingTimeSummary = readingTime
        self.repeatedWords = formattedRepeated
        self.summary = Self.formatSummary(
            analysis: analysis,
            readingTime: readingTime,
            formattedRepeatedWords: formattedRepeated
        )
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(summary)",
            subtitle: "\(readingTimeSummary)"
        )
    }

    public static func == (lhs: TextAnalysisIntentResult, rhs: TextAnalysisIntentResult) -> Bool {
        lhs.wordCount == rhs.wordCount &&
            lhs.characterCount == rhs.characterCount &&
            lhs.lineCount == rhs.lineCount &&
            lhs.estimatedReadingTimeSeconds == rhs.estimatedReadingTimeSeconds &&
            lhs.readingTimeSummary == rhs.readingTimeSummary &&
            lhs.repeatedWords == rhs.repeatedWords &&
            lhs.summary == rhs.summary
    }

    public nonisolated static func formatReadingTime(seconds: Int) -> String {
        let clamped = max(0, seconds)
        if clamped == 0 {
            return "0 sec"
        }
        if clamped < 60 {
            return "< 1 min"
        }

        let minutes = clamped / 60
        let remainingSeconds = clamped % 60
        if remainingSeconds == 0 {
            return "\(minutes) min"
        }
        return "\(minutes) min \(remainingSeconds) sec"
    }

    public nonisolated static func formatSummary(
        analysis: TextAnalysisResult,
        readingTime: String,
        formattedRepeatedWords: [String]
    ) -> String {
        let wordLabel = analysis.wordCount == 1 ? "word" : "words"
        let lineLabel = analysis.lineCount == 1 ? "line" : "lines"
        let characterLabel = analysis.characterCount == 1 ? "character" : "characters"

        var base = "\(analysis.wordCount) \(wordLabel), \(analysis.lineCount) \(lineLabel), "
            + "\(analysis.characterCount) \(characterLabel). "
            + "Estimated reading time: \(readingTime)."

        if !formattedRepeatedWords.isEmpty {
            let preview = formattedRepeatedWords.prefix(3).joined(separator: ", ")
            base += " Repeated words: \(preview)."
        }

        return base
    }
}

public struct AnalyzeTextIntent: AppIntent {
    public static let title: LocalizedStringResource = "Analyze Text"
    public static let description = IntentDescription(
        "Counts words, lines, estimated reading time, and repeated words locally without network access."
    )
    public static let openAppWhenRun: Bool = false

    @Parameter(
        title: "Text",
        description: "Explicitly provided text to analyze locally."
    )
    public var text: String

    public static var parameterSummary: some ParameterSummary {
        Summary("Analyze \(\.$text)")
    }

    public init() {}

    public init(text: String) {
        self.text = text
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<TextAnalysisIntentResult> & ProvidesDialog {
        try await perform(using: LocalTextAnalyzer())
    }

    public func perform(
        using analyzer: any TextAnalyzing
    ) async throws -> some IntentResult & ReturnsValue<TextAnalysisIntentResult> & ProvidesDialog {
        let output = try await Self.execute(text: text, analyzer: analyzer)
        return .result(value: output, dialog: "\(output.summary)")
    }

    public static func execute(
        text: String,
        analyzer: any TextAnalyzing = LocalTextAnalyzer()
    ) async throws -> TextAnalysisIntentResult {
        try Task.checkCancellation()

        do {
            let analysis = try await analyzer.analyze(text)
            try Task.checkCancellation()
            return TextAnalysisIntentResult(analysis: analysis)
        } catch let error as TextAnalysisError {
            switch error {
            case .emptyInput:
                throw AnalyzeTextIntentError.emptyInput
            case let .inputTooLarge(characterCount, limit):
                throw AnalyzeTextIntentError.inputTooLarge(characterCount: characterCount, limit: limit)
            case .invalidConfiguration:
                throw AnalyzeTextIntentError.invalidConfiguration
            }
        }
    }
}

public nonisolated struct __MODULE__ShortcutsProvider: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AnalyzeTextIntent(),
            phrases: [
                "Analyze text in \(.applicationName)",
                "Count words with \(.applicationName)",
            ],
            shortTitle: "Analyze Text",
            systemImageName: "doc.text.magnifyingglass"
        )
    }
}
