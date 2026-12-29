import Foundation
import PrivacyRecipes
import Testing

@Suite("PrivacyLogger recipe")
struct PrivacyLoggerTests {
    @Test("Never emits raw user content, prompts, completions, or secrets")
    func redactsSensitivePayloads() {
        let sink = RecordingLogSink()
        let logger = PrivacyLogger(category: "analysis", sink: sink)

        let rawUserNote = "Private journal entry about medical appointment at 3pm."
        let rawPrompt = "Summarize this confidential tax worksheet."
        let rawCompletion = "Confidential summary: total deduction $4,200."
        let syntheticSecret = "sk-syntheticFixtureSecretKey1234567890"

        logger.info(
            "analysis.completed",
            fields: [
                .publicMetadata(key: "status", value: "ok"),
                .publicMetadata(key: "duration_ms", value: "14"),
                .redacted(key: "input", value: RedactedText(rawUserNote)),
                .redacted(key: "prompt", value: RedactedText(rawPrompt)),
                .redacted(key: "completion", value: RedactedText(rawCompletion)),
                .redacted(key: "credential", value: RedactedText(syntheticSecret)),
            ]
        )

        let entries = sink.snapshot()
        #expect(entries.count == 1)
        let message = entries[0].renderedMessage

        #expect(message.contains("analysis.completed"))
        #expect(message.contains("status=ok"))
        #expect(message.contains("duration_ms=14"))
        #expect(message.contains("input=<redacted:\(rawUserNote.utf8.count)B>"))
        #expect(message.contains("prompt=<redacted:\(rawPrompt.utf8.count)B>"))
        #expect(message.contains("completion=<redacted:\(rawCompletion.utf8.count)B>"))
        #expect(message.contains("credential=<redacted:\(syntheticSecret.utf8.count)B>"))

        #expect(!message.contains(rawUserNote))
        #expect(!message.contains(rawPrompt))
        #expect(!message.contains(rawCompletion))
        #expect(!message.contains(syntheticSecret))
    }

    @Test("Sanitizes accidental token patterns in public metadata")
    func sanitizesAccidentalSecretsInPublicFields() {
        let sink = RecordingLogSink()
        let logger = PrivacyLogger(category: "network", sink: sink)

        let bearer = "Bearer syntheticTokenPayload987654321"
        let apiKey = "api_key=syntheticApiSecretValue"
        let skKey = "sk-syntheticExampleKeyABCDEF123456"

        logger.warning(
            "request.rejected",
            fields: [
                .publicMetadata(key: "header", value: bearer),
                .publicMetadata(key: "detail", value: "failed with \(apiKey) and \(skKey)"),
            ]
        )

        let entries = sink.snapshot()
        #expect(entries.count == 1)
        let message = entries[0].renderedMessage

        #expect(!message.contains("syntheticTokenPayload987654321"))
        #expect(!message.contains("syntheticApiSecretValue"))
        #expect(!message.contains("sk-syntheticExampleKeyABCDEF123456"))
        #expect(message.contains("<redacted-secret>"))
    }

    @Test("RedactedText string interpolation never exposes original text")
    func redactedTextInterpolation() {
        let secret = "do-not-print-this-raw-user-string"
        let wrapped = RedactedText(secret)

        #expect("\(wrapped)" == "<redacted:\(secret.utf8.count)B>")
        #expect(wrapped.debugDescription == "<redacted:\(secret.utf8.count)B>")
        #expect(!"\(wrapped)".contains(secret))
    }
}
