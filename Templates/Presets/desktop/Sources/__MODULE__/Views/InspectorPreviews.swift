import __MODULE__Core
import SwiftUI

private struct PreviewTextAnalyzer: TextAnalyzing {
    let configuration = TextAnalysisConfiguration()
    let cannedResult: TextAnalysisResult

    func analyze(_ text: String) async throws -> TextAnalysisResult {
        cannedResult
    }
}

@MainActor
private enum InspectorPreviewFixtures {
    static let sampleText = """
    Swift on macOS rewards clear separation between UI-agnostic core logic and native views.
    Local analysis runs offline, preserves privacy, and keeps interface updates responsive.
    Responsive design scales cleanly across narrow windows, larger text, and longer translations.
    """

    static let sampleResult = TextAnalysisResult(
        wordCount: 38,
        characterCount: 274,
        lineCount: 3,
        estimatedReadingTimeSeconds: 12,
        repeatedWords: [
            RepeatedWord(word: "responsive", count: 2),
            RepeatedWord(word: "local", count: 2),
            RepeatedWord(word: "analysis", count: 2),
        ]
    )

    static func completedViewModel() -> TextInspectorViewModel {
        TextInspectorViewModel(
            analyzer: PreviewTextAnalyzer(cannedResult: sampleResult),
            initialText: sampleText,
            initialState: .completed(sampleResult),
            sampleTextLoader: { sampleText }
        )
    }

    static func emptyViewModel() -> TextInspectorViewModel {
        TextInspectorViewModel(
            analyzer: PreviewTextAnalyzer(cannedResult: sampleResult),
            initialText: "",
            initialState: .idle,
            sampleTextLoader: { sampleText }
        )
    }

    static func failedViewModel() -> TextInspectorViewModel {
        TextInspectorViewModel(
            analyzer: PreviewTextAnalyzer(cannedResult: sampleResult),
            initialText: sampleText,
            initialState: .failed("Input exceeds the configured character limit of 200,000."),
            sampleTextLoader: { sampleText }
        )
    }
}

#Preview("Default Completed") {
    ContentView(viewModel: InspectorPreviewFixtures.completedViewModel())
        .frame(width: 900, height: 600)
}

#Preview("Empty State") {
    ContentView(viewModel: InspectorPreviewFixtures.emptyViewModel())
        .frame(width: 900, height: 600)
}

#Preview("Narrow Window") {
    ContentView(viewModel: InspectorPreviewFixtures.completedViewModel())
        .frame(width: 420, height: 520)
}

#Preview("Larger Dynamic Type") {
    ContentView(viewModel: InspectorPreviewFixtures.completedViewModel())
        .environment(\.dynamicTypeSize, .accessibility2)
        .frame(width: 640, height: 720)
}

#Preview("Dark Appearance") {
    ContentView(viewModel: InspectorPreviewFixtures.completedViewModel())
        .preferredColorScheme(.dark)
        .frame(width: 900, height: 600)
}

#Preview("Longer Translation (German)") {
    ContentView(viewModel: InspectorPreviewFixtures.completedViewModel())
        .environment(\.locale, Locale(identifier: "de"))
        .frame(width: 820, height: 600)
}

#Preview("Increased Contrast") {
    ContentView(viewModel: InspectorPreviewFixtures.completedViewModel())
        .environment(\.inspectorContrastOverride, .increased)
        .frame(width: 900, height: 600)
}

#Preview("Recoverable Error") {
    ContentView(viewModel: InspectorPreviewFixtures.failedViewModel())
        .frame(width: 820, height: 560)
}
