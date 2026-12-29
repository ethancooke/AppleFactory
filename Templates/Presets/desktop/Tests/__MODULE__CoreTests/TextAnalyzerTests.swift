import Foundation
import Testing

@testable import __MODULE__Core

@Suite("LocalTextAnalyzer")
struct TextAnalyzerTests {

    @Test("Rejects blank and whitespace-only input", arguments: [
        "",
        "   ",
        "\n\r\n\t",
        "\u{00A0}\u{2003}\u{3000}",
    ])
    func rejectsBlankInput(input: String) async {
        let analyzer = LocalTextAnalyzer()
        await #expect(throws: TextAnalysisError.emptyInput) {
            _ = try await analyzer.analyze(input)
        }
    }

    @Test("Rejects input exceeding maximumCharacters with exact counts")
    func rejectsOversizedInput() async throws {
        let config = TextAnalysisConfiguration(maximumCharacters: 12)
        let analyzer = LocalTextAnalyzer(configuration: config)

        let atLimit = String(repeating: "a", count: 12)
        let ok = try await analyzer.analyze(atLimit)
        #expect(ok.characterCount == 12)
        #expect(ok.wordCount == 1)

        let overLimit = String(repeating: "a", count: 13)
        await #expect(throws: TextAnalysisError.inputTooLarge(characterCount: 13, limit: 12)) {
            _ = try await analyzer.analyze(overLimit)
        }
    }

    @Test("Validates configuration bounds")
    func rejectsInvalidConfiguration() async {
        let invalidConfigs = [
            TextAnalysisConfiguration(maximumCharacters: 0),
            TextAnalysisConfiguration(maximumCharacters: -5),
            TextAnalysisConfiguration(wordsPerMinute: 0),
            TextAnalysisConfiguration(wordsPerMinute: -100),
            TextAnalysisConfiguration(maxRepeatedWords: -1),
            TextAnalysisConfiguration(minimumRepeatedWordLength: 0),
        ]

        for config in invalidConfigs {
            let analyzer = LocalTextAnalyzer(configuration: config)
            do {
                _ = try await analyzer.analyze("valid sample text")
                Issue.record("Expected invalidConfiguration for \(config)")
            } catch let error as TextAnalysisError {
                if case .invalidConfiguration(let message) = error {
                    #expect(!message.isEmpty)
                    #expect(error.errorDescription?.contains(message) == true)
                } else {
                    Issue.record("Unexpected TextAnalysisError: \(error)")
                }
            } catch {
                Issue.record("Unexpected error type: \(error)")
            }
        }
    }

    @Test("Counts lines consistently across LF, CRLF, CR, and trailing newlines")
    func countsLinesCleanly() async throws {
        let analyzer = LocalTextAnalyzer()

        #expect(try await analyzer.analyze("single line").lineCount == 1)
        #expect(try await analyzer.analyze("single line\n").lineCount == 1)
        #expect(try await analyzer.analyze("first\nsecond").lineCount == 2)
        #expect(try await analyzer.analyze("first\nsecond\n").lineCount == 2)
        #expect(try await analyzer.analyze("first\r\nsecond\r\n").lineCount == 2)
        #expect(try await analyzer.analyze("first\rsecond").lineCount == 2)
        #expect(try await analyzer.analyze("first\n\nthird").lineCount == 3)
        #expect(try await analyzer.analyze("\nsecond").lineCount == 2)
    }

    @Test("Handles Unicode, accented characters, contractions, punctuation, CJK, and emoji scalars")
    func handlesUnicodeAndPunctuation() async throws {
        let analyzer = LocalTextAnalyzer()
        // Use Unicode scalar escapes to exercise emoji handling without embedding raw emoji in source.
        let text = "Café, café! Don't stop—CAFÉ notes \u{1F4DD}: “swift” & swift; 日本語テスト 日本語テスト."
        let result = try await analyzer.analyze(text)

        #expect(result.characterCount == text.count)
        #expect(result.lineCount == 1)
        #expect(result.wordCount >= 8)

        let repeatedMap = Dictionary(uniqueKeysWithValues: result.repeatedWords.map { ($0.word, $0.count) })
        #expect(repeatedMap["café"] == 3)
        #expect(repeatedMap["swift"] == 2)
    }

    @Test("Handles punctuation-only input with zero words and zero reading time")
    func handlesPunctuationOnlyInput() async throws {
        let analyzer = LocalTextAnalyzer()
        let result = try await analyzer.analyze("... --- !!!")

        #expect(result.wordCount == 0)
        #expect(result.characterCount == 11)
        #expect(result.lineCount == 1)
        #expect(result.estimatedReadingTimeSeconds == 0)
        #expect(result.repeatedWords.isEmpty)
    }

    @Test("Sorts repeated word ties alphabetically and respects length and cap settings")
    func sortsTiesDeterministicallyAndRespectsLimits() async throws {
        let config = TextAnalysisConfiguration(
            maximumCharacters: 10_000,
            wordsPerMinute: 200,
            maxRepeatedWords: 3,
            minimumRepeatedWordLength: 3
        )
        let analyzer = LocalTextAnalyzer(configuration: config)
        let text = "go go go to to to zebra zebra alpha alpha beta beta gamma gamma delta delta delta"
        let result = try await analyzer.analyze(text)

        #expect(result.repeatedWords == [
            RepeatedWord(word: "delta", count: 3),
            RepeatedWord(word: "alpha", count: 2),
            RepeatedWord(word: "beta", count: 2),
        ])

        let zeroRepeatedAnalyzer = LocalTextAnalyzer(
            configuration: TextAnalysisConfiguration(maxRepeatedWords: 0)
        )
        let zeroResult = try await zeroRepeatedAnalyzer.analyze(text)
        #expect(zeroResult.repeatedWords.isEmpty)
        #expect(zeroResult.wordCount == result.wordCount)
    }

    @Test("Calculates reading time rounded up to whole seconds")
    func calculatesReadingTime() async throws {
        let analyzer = LocalTextAnalyzer(configuration: TextAnalysisConfiguration(wordsPerMinute: 225))

        let oneWord = try await analyzer.analyze("Hello")
        #expect(oneWord.estimatedReadingTimeSeconds == 1)

        let exactMinute = try await analyzer.analyze(Array(repeating: "word", count: 225).joined(separator: " "))
        #expect(exactMinute.wordCount == 225)
        #expect(exactMinute.estimatedReadingTimeSeconds == 60)

        let justOverMinute = try await analyzer.analyze(Array(repeating: "word", count: 226).joined(separator: " "))
        #expect(justOverMinute.wordCount == 226)
        #expect(justOverMinute.estimatedReadingTimeSeconds == 61)
    }

    @Test("Analyzes large 150,000-character input accurately with bounded repeated words")
    func analyzesLargeInput() async throws {
        let sentence = "Apple Silicon keeps offline notes fast, private, and responsive across drafts.\n"
        let repeatCount = 150_000 / sentence.count
        let largeText = String(repeating: sentence, count: repeatCount)
        #expect(largeText.count <= TextAnalysisConfiguration.defaultMaximumCharacters)
        #expect(largeText.count >= 149_000)

        let analyzer = LocalTextAnalyzer()
        let result = try await analyzer.analyze(largeText)

        #expect(result.characterCount == largeText.count)
        #expect(result.lineCount == repeatCount)
        #expect(result.wordCount == repeatCount * 11)
        #expect(result.repeatedWords.count == TextAnalysisConfiguration.defaultMaxRepeatedWords)
        #expect(result.repeatedWords.allSatisfy { $0.count == repeatCount })
        #expect(result.repeatedWords.first?.word == "across")
    }

    @Test("Pre-canceled task throws CancellationError immediately")
    func preCanceledTaskThrowsCancellationError() async {
        let analyzer = LocalTextAnalyzer()
        let task = Task {
            try await analyzer.analyze("Sample text for cancellation.")
        }
        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }

    @Test("Mid-flight cancellation stops tokenization at checkpoint and throws CancellationError")
    func midFlightCancellationStopsPromptly() async {
        let largeText = String(repeating: "signal clarity focus notes draft ", count: 3_000)
        let checkpointsReached = LockedValue(0)
        let taskHandle = LockedValue<Task<TextAnalysisResult, Error>?>(nil)

        let analyzer = LocalTextAnalyzer(
            onCancellationCheckpoint: { tokenCount in
                checkpointsReached.withLock { $0 += 1 }
                if tokenCount >= 256 {
                    taskHandle.withLock { $0?.cancel() }
                }
            }
        )

        let task = Task {
            try await analyzer.analyze(largeText)
        }
        taskHandle.withLock { $0 = task }

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }

        // Total tokens are 15,000 (~58 checkpoints); stopping promptly after cancellation
        // ensures we abort near the first checkpoint instead of scanning the entire document.
        let reached = checkpointsReached.withLock { $0 }
        #expect(reached >= 1)
        #expect(reached <= 4)
    }

    @Test("Executes off the main thread when invoked from @MainActor directly or via protocol")
    @MainActor
    func executesOffMainActor() async throws {
        // Control check: under NonisolatedNonsendingByDefault, a plain nonisolated async helper
        // inherits caller isolation and remains on the main thread when awaited from @MainActor.
        let controlWasOnMainThread = await Self.nonConcurrentMainThreadProbe()
        #expect(controlWasOnMainThread)

        let directMainThreadFlags = LockedValue<[Bool]>([])
        let directAnalyzer = LocalTextAnalyzer(
            onAnalyzeStart: { isMain in
                directMainThreadFlags.withLock { $0.append(isMain) }
            }
        )

        let directResult = try await directAnalyzer.analyze("Direct @concurrent call from MainActor.")
        #expect(directResult.wordCount == 5)
        #expect(directMainThreadFlags.withLock { $0 } == [false])

        let existentialMainThreadFlags = LockedValue<[Bool]>([])
        let service: any TextAnalyzing = LocalTextAnalyzer(
            onAnalyzeStart: { isMain in
                existentialMainThreadFlags.withLock { $0.append(isMain) }
            }
        )

        let existentialResult = try await service.analyze("Protocol call through TextAnalyzing from MainActor.")
        #expect(existentialResult.wordCount == 6)
        #expect(existentialMainThreadFlags.withLock { $0 } == [false])
    }

    private nonisolated static func nonConcurrentMainThreadProbe() async -> Bool {
        pthread_main_np() != 0
    }

    @Test("Provides user-readable localized error descriptions")
    func providesErrorDescriptions() {
        #expect(TextAnalysisError.emptyInput.errorDescription?.isEmpty == false)
        #expect(
            TextAnalysisError.inputTooLarge(characterCount: 500, limit: 200)
                .errorDescription?
                .contains("500") == true
        )
        #expect(
            TextAnalysisError.invalidConfiguration("bad limit")
                .errorDescription?
                .contains("bad limit") == true
        )
    }
}

private final class LockedValue<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
