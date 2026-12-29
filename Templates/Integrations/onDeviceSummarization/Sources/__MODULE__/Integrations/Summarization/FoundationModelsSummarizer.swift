import __MODULE__Core
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

// Explicit nonisolated keeps this Sendable adapter outside the app target's default
// MainActor isolation so model checks and inference do not block the UI actor.
public nonisolated struct FoundationModelsSummarizer: TextSummarizing {
    public let configuration: SummarizationConfiguration

    private static let instructionsText = """
        Summarize the user-provided text concisely in plain language. \
        Preserve factual meaning, do not invent details, and return only the summary text.
        """

    public init(configuration: SummarizationConfiguration = SummarizationConfiguration()) {
        self.configuration = configuration
    }

    public func checkAvailability(for locale: Locale = .current) -> SummarizationAvailability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available:
                guard model.supportsLocale(locale) else {
                    return .unsupportedLanguage(localeIdentifier: locale.identifier)
                }
                return .available
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible:
                    return .deviceNotEligible
                case .appleIntelligenceNotEnabled:
                    return .appleIntelligenceNotEnabled
                case .modelNotReady:
                    return .modelNotReady
                @unknown default:
                    return .unavailable(reason: "System language model unavailable")
                }
            }
        } else {
            return .unsupportedOS
        }
        #else
        return .unsupportedOS
        #endif
    }

    public func summarize(_ text: String, locale: Locale = .current) async throws -> SummaryProposal {
        try Task.checkCancellation()

        // Validate bounds before touching any system model API so invalid inputs fail fast
        // without triggering availability or model infrastructure.
        let trimmedInput = try configuration.validateInput(text)
        let sourceCharacterCount = text.count

        let availability = checkAvailability(for: locale)
        guard availability.isAvailable else {
            throw SummarizationError.unavailable(availability)
        }

        try Task.checkCancellation()

        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let rawResponse = try await generateOnDeviceSummary(
                for: trimmedInput,
                sourceCharacterCount: sourceCharacterCount,
                locale: locale
            )
            try Task.checkCancellation()
            return try configuration.makeProposal(
                from: rawResponse,
                sourceCharacterCount: sourceCharacterCount
            )
        } else {
            throw SummarizationError.unavailable(.unsupportedOS)
        }
        #else
        throw SummarizationError.unavailable(.unsupportedOS)
        #endif
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    @concurrent
    private func generateOnDeviceSummary(
        for text: String,
        sourceCharacterCount: Int,
        locale: Locale
    ) async throws -> String {
        try Task.checkCancellation()

        // Create a fresh ephemeral session per explicit invocation and discard it immediately
        // afterward so no transcript or model history is retained across requests.
        let session = LanguageModelSession(
            model: .default,
            instructions: Instructions(Self.instructionsText)
        )
        let options = GenerationOptions(
            maximumResponseTokens: configuration.maximumResponseTokens
        )
        let prompt = Prompt("Summarize the following text:\n\n\(text)")

        do {
            let response = try await session.respond(to: prompt, options: options)
            try Task.checkCancellation()
            return response.content
        } catch is CancellationError {
            throw CancellationError()
        } catch let generationError as LanguageModelSession.GenerationError {
            throw Self.mapGenerationError(
                generationError,
                sourceCharacterCount: sourceCharacterCount,
                maximumInputCharacters: configuration.maximumInputCharacters,
                locale: locale
            )
        } catch {
            throw SummarizationError.generationFailed(
                "On-device summarization could not be completed. Your text was not modified."
            )
        }
    }

    @available(macOS 26.0, *)
    private static func mapGenerationError(
        _ error: LanguageModelSession.GenerationError,
        sourceCharacterCount: Int,
        maximumInputCharacters: Int,
        locale: Locale
    ) -> SummarizationError {
        // Never include debugDescription or prompt/output text in surfaced error messages.
        switch error {
        case .exceededContextWindowSize:
            return .inputTooLarge(
                characterCount: sourceCharacterCount,
                limit: maximumInputCharacters
            )
        case .assetsUnavailable:
            return .unavailable(.modelNotReady)
        case .unsupportedLanguageOrLocale:
            return .unavailable(.unsupportedLanguage(localeIdentifier: locale.identifier))
        case .guardrailViolation, .refusal, .decodingFailure, .unsupportedGuide:
            return .unusableResponse
        case .rateLimited, .concurrentRequests:
            return .generationFailed(
                "The on-device model is busy right now. Wait a moment and try again."
            )
        @unknown default:
            return .generationFailed(
                "On-device summarization could not be completed. Your text was not modified."
            )
        }
    }
    #endif
}
