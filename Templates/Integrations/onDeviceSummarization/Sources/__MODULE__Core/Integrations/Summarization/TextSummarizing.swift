import Foundation

public struct SummarizationConfiguration: Sendable, Equatable, Hashable {
    public static let defaultMaximumInputCharacters = 12_000
    public static let defaultMaximumOutputCharacters = 1_200
    public static let defaultMinimumInputCharacters = 40
    public static let defaultMaximumResponseTokens = 256

    public let maximumInputCharacters: Int
    public let maximumOutputCharacters: Int
    public let minimumInputCharacters: Int
    public let maximumResponseTokens: Int

    public init(
        maximumInputCharacters: Int = Self.defaultMaximumInputCharacters,
        maximumOutputCharacters: Int = Self.defaultMaximumOutputCharacters,
        minimumInputCharacters: Int = Self.defaultMinimumInputCharacters,
        maximumResponseTokens: Int = Self.defaultMaximumResponseTokens
    ) {
        self.maximumInputCharacters = max(1, maximumInputCharacters)
        self.maximumOutputCharacters = max(1, maximumOutputCharacters)
        self.minimumInputCharacters = max(0, minimumInputCharacters)
        self.maximumResponseTokens = max(1, maximumResponseTokens)
    }

    public func isBelowRecommendedMinimum(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count < minimumInputCharacters
    }

    public func validateInput(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SummarizationError.emptyInput
        }

        let characterCount = text.count
        if characterCount > maximumInputCharacters {
            throw SummarizationError.inputTooLarge(
                characterCount: characterCount,
                limit: maximumInputCharacters
            )
        }

        return trimmed
    }

    public func makeProposal(
        from rawResponse: String,
        sourceCharacterCount: Int,
        previouslyTruncated: Bool = false
    ) throws -> SummaryProposal {
        let trimmed = rawResponse.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw SummarizationError.emptyResponse
        }

        let sanitizedScalars = trimmed.unicodeScalars.filter { scalar in
            if scalar == "\n" || scalar == "\t" {
                return true
            }
            return !CharacterSet.controlCharacters.contains(scalar)
        }
        let cleaned = String(String.UnicodeScalarView(sanitizedScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleaned.isEmpty else {
            throw SummarizationError.emptyResponse
        }

        guard cleaned.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else {
            throw SummarizationError.unusableResponse
        }

        if cleaned.count <= maximumOutputCharacters {
            return SummaryProposal(
                summaryText: cleaned,
                sourceCharacterCount: sourceCharacterCount,
                truncatedOutput: previouslyTruncated
            )
        }

        let bounded = Self.truncate(cleaned, toMaximumCharacters: maximumOutputCharacters)
        return SummaryProposal(
            summaryText: bounded,
            sourceCharacterCount: sourceCharacterCount,
            truncatedOutput: true
        )
    }

    private static func truncate(_ text: String, toMaximumCharacters limit: Int) -> String {
        guard text.count > limit else { return text }
        guard limit > 3 else {
            return String(text.prefix(limit))
        }

        let ellipsis = "..."
        let contentBudget = limit - ellipsis.count
        let prefixSlice = text.prefix(contentBudget)

        // Prefer trimming at a word boundary near the end so summaries do not cut mid-word.
        if let lastSpace = prefixSlice.lastIndex(where: { $0.isWhitespace || $0.isNewline }) {
            let candidate = prefixSlice[..<lastSpace].trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.count >= max(1, contentBudget / 2) {
                return candidate + ellipsis
            }
        }

        let hardTrimmed = String(prefixSlice).trimmingCharacters(in: .whitespacesAndNewlines)
        if hardTrimmed.isEmpty {
            return String(text.prefix(limit))
        }
        return hardTrimmed + ellipsis
    }
}

public enum SummarizationAvailability: Sendable, Equatable, Hashable {
    case available
    case unsupportedOS
    case deviceNotEligible
    case appleIntelligenceNotEnabled
    case modelNotReady
    case unsupportedLanguage(localeIdentifier: String)
    case unavailable(reason: String)

    public var isAvailable: Bool {
        self == .available
    }

    public var userMessage: String {
        switch self {
        case .available:
            return "On-device summarization is ready. Summaries run locally without sending text off this Mac."
        case .unsupportedOS:
            return "On-device summarization requires macOS 26 or later. Local text analysis still works fully offline."
        case .deviceNotEligible:
            return "This Mac does not support on-device Foundation Models. Local text analysis still works fully offline."
        case .appleIntelligenceNotEnabled:
            return "Apple Intelligence is turned off in System Settings. Enable it to summarize locally; local text analysis still works fully offline."
        case .modelNotReady:
            return "The on-device language model is not ready yet. Try again later; local text analysis still works fully offline."
        case .unsupportedLanguage(let localeIdentifier):
            return "On-device summarization does not support the current language (\(localeIdentifier)). Local text analysis still works fully offline."
        case .unavailable(let reason):
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "On-device summarization is currently unavailable. Local text analysis still works fully offline."
            }
            return "On-device summarization is unavailable (\(trimmed)). Local text analysis still works fully offline."
        }
    }
}

public enum SummarizationError: Error, Sendable, Equatable, LocalizedError {
    case emptyInput
    case inputTooLarge(characterCount: Int, limit: Int)
    case unavailable(SummarizationAvailability)
    case emptyResponse
    case unusableResponse
    case generationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Enter or select text before requesting a local summary."
        case let .inputTooLarge(characterCount, limit):
            return "Text length (\(characterCount.formatted()) characters) exceeds the \(limit.formatted())-character summarization limit."
        case let .unavailable(availability):
            return availability.userMessage
        case .emptyResponse:
            return "The on-device model returned an empty summary. Your text was not modified."
        case .unusableResponse:
            return "The on-device model returned an unusable summary. Your text was not modified."
        case let .generationFailed(detail):
            let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "On-device summarization could not be completed. Your text was not modified."
            }
            return trimmed
        }
    }
}

public struct SummaryProposal: Sendable, Equatable, Hashable {
    public let summaryText: String
    public let sourceCharacterCount: Int
    public let truncatedOutput: Bool

    public init(
        summaryText: String,
        sourceCharacterCount: Int,
        truncatedOutput: Bool = false
    ) {
        self.summaryText = summaryText
        self.sourceCharacterCount = sourceCharacterCount
        self.truncatedOutput = truncatedOutput
    }
}

public protocol TextSummarizing: Sendable {
    var configuration: SummarizationConfiguration { get }
    func checkAvailability(for locale: Locale) -> SummarizationAvailability
    func summarize(_ text: String, locale: Locale) async throws -> SummaryProposal
}
