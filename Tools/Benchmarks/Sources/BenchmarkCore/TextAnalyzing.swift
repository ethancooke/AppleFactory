import Foundation

public protocol TextAnalyzing: Sendable {
    var configuration: TextAnalysisConfiguration { get }
    func analyze(_ text: String) async throws -> TextAnalysisResult
}

public struct LocalTextAnalyzer: TextAnalyzing, Sendable {
    private static let characterCancellationStride = 4096
    private static let tokenCancellationStride = 256

    public let configuration: TextAnalysisConfiguration
    private let onAnalyzeStart: (@Sendable (Bool) -> Void)?
    private let onCancellationCheckpoint: (@Sendable (Int) -> Void)?

    public init(configuration: TextAnalysisConfiguration = TextAnalysisConfiguration()) {
        self.configuration = configuration
        self.onAnalyzeStart = nil
        self.onCancellationCheckpoint = nil
    }

    internal init(
        configuration: TextAnalysisConfiguration = TextAnalysisConfiguration(),
        onAnalyzeStart: (@Sendable (Bool) -> Void)? = nil,
        onCancellationCheckpoint: (@Sendable (Int) -> Void)? = nil
    ) {
        self.configuration = configuration
        self.onAnalyzeStart = onAnalyzeStart
        self.onCancellationCheckpoint = onCancellationCheckpoint
    }

    // Explicit @concurrent keeps CPU-bound tokenization off the caller's actor even when
    // NonisolatedNonsendingByDefault is enabled.
    @concurrent
    public func analyze(_ text: String) async throws -> TextAnalysisResult {
        onAnalyzeStart?(Self.isExecutingOnMainThread())
        try Task.checkCancellation()
        try configuration.validate()

        let whitespace = CharacterSet.whitespacesAndNewlines
        if text.unicodeScalars.allSatisfy({ whitespace.contains($0) }) {
            throw TextAnalysisError.emptyInput
        }

        let (characterCount, lineCount) = try Self.countCharactersAndLines(in: text)
        if characterCount > configuration.maximumCharacters {
            throw TextAnalysisError.inputTooLarge(
                characterCount: characterCount,
                limit: configuration.maximumCharacters
            )
        }

        var wordCount = 0
        var frequencies: [String: Int] = [:]
        var canceled = false

        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords]) { substring, _, _, stop in
            guard let substring else { return }
            wordCount += 1

            if wordCount & (Self.tokenCancellationStride - 1) == 0 {
                onCancellationCheckpoint?(wordCount)
                if Task.isCancelled {
                    canceled = true
                    stop = true
                    return
                }
            }

            if configuration.maxRepeatedWords > 0 {
                let normalized = substring.lowercased()
                if normalized.count >= configuration.minimumRepeatedWordLength {
                    frequencies[normalized, default: 0] += 1
                }
            }
        }

        if canceled || Task.isCancelled {
            throw CancellationError()
        }

        let repeatedWords: [RepeatedWord]
        if configuration.maxRepeatedWords == 0 || frequencies.isEmpty {
            repeatedWords = []
        } else {
            let candidates = frequencies.compactMap { word, count -> RepeatedWord? in
                guard count >= 2 else { return nil }
                return RepeatedWord(word: word, count: count)
            }
            let sorted = candidates.sorted { lhs, rhs in
                if lhs.count != rhs.count {
                    return lhs.count > rhs.count
                }
                return lhs.word < rhs.word
            }
            repeatedWords = Array(sorted.prefix(configuration.maxRepeatedWords))
        }

        let estimatedReadingTimeSeconds = wordCount == 0
            ? 0
            : max(1, Int((Double(wordCount) * 60.0 / Double(configuration.wordsPerMinute)).rounded(.up)))

        return TextAnalysisResult(
            wordCount: wordCount,
            characterCount: characterCount,
            lineCount: lineCount,
            estimatedReadingTimeSeconds: estimatedReadingTimeSeconds,
            repeatedWords: repeatedWords
        )
    }

    private static func countCharactersAndLines(in text: String) throws -> (Int, Int) {
        var characterCount = 0
        var lineCount = 0
        var endedWithNewline = false

        for character in text {
            characterCount += 1
            if characterCount & (characterCancellationStride - 1) == 0 {
                try Task.checkCancellation()
            }
            if character.isNewline {
                lineCount += 1
                endedWithNewline = true
            } else {
                endedWithNewline = false
            }
        }

        if characterCount > 0 && !endedWithNewline {
            lineCount += 1
        }

        return (characterCount, lineCount)
    }

    private static func isExecutingOnMainThread() -> Bool {
        pthread_main_np() != 0
    }
}
