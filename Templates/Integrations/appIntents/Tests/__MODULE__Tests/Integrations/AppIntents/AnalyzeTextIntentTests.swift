@testable import __MODULE__
import __MODULE__Core
import AppIntents
import Foundation
import Testing

@Suite("AnalyzeTextIntent")
struct AnalyzeTextIntentTests {
    @Test("Valid text produces accurate metrics, repeated words, and accessible dialog")
    func validTextAnalysis() async throws {
        let sample = "Swift makes local tools fast.\nSwift keeps local tools private."
        let intent = AnalyzeTextIntent(text: sample)
        let result = try await intent.perform(using: LocalTextAnalyzer())

        let value = try #require(result.value)
        #expect(value.wordCount == 10)
        #expect(value.characterCount == sample.count)
        #expect(value.lineCount == 2)
        #expect(value.estimatedReadingTimeSeconds == 3)
        #expect(value.readingTimeSummary == "< 1 min")
        #expect(value.repeatedWords == ["local (2)", "swift (2)", "tools (2)"])
        #expect(value.summary.contains("10 words"))
        #expect(value.summary.contains("2 lines"))
        #expect(value.summary.contains("Estimated reading time: < 1 min."))
        #expect(value.summary.contains("Repeated words: local (2), swift (2), tools (2)."))

        let container = try #require(
            result as? IntentResultContainer<TextAnalysisIntentResult, Never, Never, IntentDialog>
        )
        #expect(container.dialog != nil)
        #expect(String(localized: value.displayRepresentation.title) == value.summary)
    }

    @Test("Single-word text uses singular labels and omits repeated words section")
    func singularSummaryFormatting() async throws {
        let output = try await AnalyzeTextIntent.execute(
            text: "Hello",
            analyzer: LocalTextAnalyzer()
        )

        #expect(output.wordCount == 1)
        #expect(output.lineCount == 1)
        #expect(output.characterCount == 5)
        #expect(output.repeatedWords.isEmpty)
        #expect(output.summary == "1 word, 1 line, 5 characters. Estimated reading time: < 1 min.")
    }

    @Test("Blank and whitespace-only input fails cleanly without leaking input")
    func blankInputFails() async {
        for input in ["", "   ", "\n\t  \n"] {
            let intent = AnalyzeTextIntent(text: input)
            await #expect(throws: AnalyzeTextIntentError.emptyInput) {
                _ = try await intent.perform(using: LocalTextAnalyzer())
            }
        }
    }

    @Test("Oversized input fails cleanly with counts and without leaking raw text")
    func oversizedInputFailsWithoutLeakingRawText() async {
        let secretToken = "TOP_SECRET_PRIVATE_NOTE_987654"
        let config = TextAnalysisConfiguration(maximumCharacters: 10)
        let analyzer = LocalTextAnalyzer(configuration: config)
        let intent = AnalyzeTextIntent(text: secretToken)

        do {
            _ = try await intent.perform(using: analyzer)
            Issue.record("Expected AnalyzeTextIntentError.inputTooLarge")
        } catch let error as AnalyzeTextIntentError {
            #expect(error == .inputTooLarge(characterCount: secretToken.count, limit: 10))
            let message = error.errorDescription ?? ""
            #expect(!message.contains(secretToken))
            #expect(message.contains("\(secretToken.count)"))
            #expect(message.contains("10"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("Canceled task throws CancellationError cleanly")
    func canceledTaskThrowsCancellationError() async {
        let fake = FakeTextAnalyzer()
        let intent = AnalyzeTextIntent(text: "Cancellation test input")

        let task = Task {
            try await intent.perform(using: fake)
        }

        await fake.waitForRequest(index: 0)
        task.cancel()
        await fake.waitForCancellation(requestIndex: 0)

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }

    @Test("Pre-canceled task stops before invoking analyzer")
    func preCanceledTaskDoesNotInvokeAnalyzer() async {
        let fake = FakeTextAnalyzer()

        let task = Task {
            try await Task.sleep(nanoseconds: 50_000_000)
            return try await AnalyzeTextIntent.execute(
                text: "Should never reach analyzer",
                analyzer: fake
            )
        }
        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(await fake.requestCount == 0)
    }

    @Test("Intent executes headlessly off the MainActor without UI state")
    func executesHeadlesslyOffMainActor() async throws {
        let task = Task.detached {
            try await AnalyzeTextIntent.execute(
                text: "Headless execution without any window or view model.",
                analyzer: LocalTextAnalyzer()
            )
        }

        let output = try await task.value
        #expect(output.wordCount == 8)
        #expect(AnalyzeTextIntent.openAppWhenRun == false)
        #expect(!__MODULE__ShortcutsProvider.appShortcuts.isEmpty)
    }
}
