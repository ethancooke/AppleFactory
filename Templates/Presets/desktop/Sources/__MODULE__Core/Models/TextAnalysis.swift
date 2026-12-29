import Foundation

public struct TextAnalysisConfiguration: Sendable, Equatable, Hashable {
    public static let defaultMaximumCharacters = 200_000
    public static let defaultWordsPerMinute = 225
    public static let defaultMaxRepeatedWords = 10
    public static let defaultMinimumRepeatedWordLength = 3

    public let minimumRepeatedWordLength: Int
    public let maximumCharacters: Int
    public let wordsPerMinute: Int
    public let maxRepeatedWords: Int

    public init(
        maximumCharacters: Int = Self.defaultMaximumCharacters,
        wordsPerMinute: Int = Self.defaultWordsPerMinute,
        maxRepeatedWords: Int = Self.defaultMaxRepeatedWords,
        minimumRepeatedWordLength: Int = Self.defaultMinimumRepeatedWordLength
    ) {
        self.maximumCharacters = maximumCharacters
        self.wordsPerMinute = wordsPerMinute
        self.maxRepeatedWords = maxRepeatedWords
        self.minimumRepeatedWordLength = minimumRepeatedWordLength
    }

    internal func validate() throws {
        guard maximumCharacters > 0 else {
            throw TextAnalysisError.invalidConfiguration("maximumCharacters must be greater than 0.")
        }
        guard wordsPerMinute > 0 else {
            throw TextAnalysisError.invalidConfiguration("wordsPerMinute must be greater than 0.")
        }
        guard maxRepeatedWords >= 0 else {
            throw TextAnalysisError.invalidConfiguration("maxRepeatedWords must be 0 or greater.")
        }
        guard minimumRepeatedWordLength >= 1 else {
            throw TextAnalysisError.invalidConfiguration("minimumRepeatedWordLength must be at least 1.")
        }
    }
}

public struct RepeatedWord: Sendable, Equatable, Hashable, Identifiable {
    public var id: String { word }
    public let word: String
    public let count: Int

    public init(word: String, count: Int) {
        self.word = word
        self.count = count
    }
}

public struct TextAnalysisResult: Sendable, Equatable, Hashable {
    public let wordCount: Int
    public let characterCount: Int
    public let lineCount: Int
    public let estimatedReadingTimeSeconds: Int
    public let repeatedWords: [RepeatedWord]

    public init(
        wordCount: Int,
        characterCount: Int,
        lineCount: Int,
        estimatedReadingTimeSeconds: Int,
        repeatedWords: [RepeatedWord]
    ) {
        self.wordCount = wordCount
        self.characterCount = characterCount
        self.lineCount = lineCount
        self.estimatedReadingTimeSeconds = estimatedReadingTimeSeconds
        self.repeatedWords = repeatedWords
    }
}

public enum TextAnalysisError: Error, Sendable, Equatable, LocalizedError {
    case emptyInput
    case inputTooLarge(characterCount: Int, limit: Int)
    case invalidConfiguration(String)

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Enter some text to analyze."
        case let .inputTooLarge(characterCount, limit):
            return "Input length (\(characterCount) characters) exceeds the \(limit)-character limit."
        case let .invalidConfiguration(reason):
            return "Invalid analysis configuration: \(reason)"
        }
    }
}
