import __MODULE__Core
import Foundation
import SwiftUI
import Testing

@testable import __MODULE__

@Suite("TextInspectorViewModel")
@MainActor
struct TextInspectorViewModelTests {

    private static let sampleResultA = TextAnalysisResult(
        wordCount: 4,
        characterCount: 22,
        lineCount: 1,
        estimatedReadingTimeSeconds: 2,
        repeatedWords: [RepeatedWord(word: "alpha", count: 2)]
    )

    private static let sampleResultB = TextAnalysisResult(
        wordCount: 12,
        characterCount: 68,
        lineCount: 2,
        estimatedReadingTimeSeconds: 5,
        repeatedWords: [RepeatedWord(word: "beta", count: 3)]
    )

    @Test("Starts in idle state with empty input and disabled actions")
    func initialIdleState() {
        let fake = FakeTextAnalyzer()
        let viewModel = TextInspectorViewModel(analyzer: fake)

        #expect(viewModel.inputText.isEmpty)
        #expect(viewModel.state == .idle)
        #expect(viewModel.lastResult == nil)
        #expect(viewModel.displayedResult == nil)
        #expect(!viewModel.isRunning)
        #expect(!viewModel.canAnalyze)
        #expect(!viewModel.canCancel)
        #expect(!viewModel.canClear)
    }

    @Test("Transitions from idle to running to completed on success")
    func successfulAnalysis() async {
        let fake = FakeTextAnalyzer()
        let viewModel = TextInspectorViewModel(analyzer: fake)
        viewModel.inputText = "Alpha beta alpha gamma"

        #expect(viewModel.canAnalyze)
        let task = viewModel.analyze()
        await fake.waitForRequest(index: 0)

        #expect(viewModel.state == .running)
        #expect(viewModel.isRunning)
        #expect(!viewModel.canAnalyze)
        #expect(viewModel.canCancel)
        #expect(await fake.input(at: 0) == "Alpha beta alpha gamma")

        await fake.resume(requestIndex: 0, with: .success(Self.sampleResultA))
        await task.value

        #expect(viewModel.state == .completed(Self.sampleResultA))
        #expect(viewModel.lastResult == Self.sampleResultA)
        #expect(viewModel.displayedResult == Self.sampleResultA)
        #expect(!viewModel.isRunning)
        #expect(viewModel.canAnalyze)
        #expect(!viewModel.canCancel)
    }

    @Test("Blank input transitions to failed while preserving input verbatim")
    func blankInputFailurePreservesInput() async {
        let fake = FakeTextAnalyzer()
        let viewModel = TextInspectorViewModel(analyzer: fake)
        let whitespaceInput = "   \n\t  "
        viewModel.inputText = whitespaceInput

        let task = viewModel.analyze()
        await fake.waitForRequest(index: 0)
        await fake.resume(requestIndex: 0, with: .failure(TextAnalysisError.emptyInput))
        await task.value

        if case .failed(let message) = viewModel.state {
            #expect(!message.isEmpty)
        } else {
            Issue.record("Expected failed state, got \(viewModel.state)")
        }
        #expect(viewModel.inputText == whitespaceInput)
    }

    @Test("Oversized input transitions to failed while preserving input verbatim")
    func oversizedInputFailurePreservesInput() async {
        let config = TextAnalysisConfiguration(maximumCharacters: 10)
        let fake = FakeTextAnalyzer(configuration: config)
        let viewModel = TextInspectorViewModel(analyzer: fake)
        let oversized = "This string is longer than ten characters."
        viewModel.inputText = oversized

        let task = viewModel.analyze()
        await fake.waitForRequest(index: 0)
        await fake.resume(
            requestIndex: 0,
            with: .failure(TextAnalysisError.inputTooLarge(characterCount: oversized.count, limit: 10))
        )
        await task.value

        if case .failed(let message) = viewModel.state {
            #expect(!message.isEmpty)
        } else {
            Issue.record("Expected failed state, got \(viewModel.state)")
        }
        #expect(viewModel.inputText == oversized)
    }

    @Test("Retry after recoverable failure preserves input and succeeds")
    func retryAfterRecoverableFailureSucceeds() async {
        let fake = FakeTextAnalyzer()
        let viewModel = TextInspectorViewModel(analyzer: fake)
        let originalText = "Preserve this exact text across retry."
        viewModel.inputText = originalText

        let firstTask = viewModel.analyze()
        await fake.waitForRequest(index: 0)
        await fake.resume(
            requestIndex: 0,
            with: .failure(TextAnalysisError.invalidConfiguration("Temporary failure"))
        )
        await firstTask.value

        if case .failed = viewModel.state {
            #expect(viewModel.inputText == originalText)
        } else {
            Issue.record("Expected failed state before retry, got \(viewModel.state)")
        }

        let retryTask = viewModel.retry()
        await fake.waitForRequest(index: 1)
        #expect(await fake.input(at: 1) == originalText)

        await fake.resume(requestIndex: 1, with: .success(Self.sampleResultB))
        await retryTask.value

        #expect(viewModel.state == .completed(Self.sampleResultB))
        #expect(viewModel.inputText == originalText)
    }

    @Test("Explicit cancellation transitions cleanly to canceled and preserves input")
    func explicitCancellation() async {
        let fake = FakeTextAnalyzer()
        let viewModel = TextInspectorViewModel(analyzer: fake)
        viewModel.inputText = "Long running local analysis"

        let task = viewModel.analyze()
        await fake.waitForRequest(index: 0)
        #expect(viewModel.state == .running)

        viewModel.cancelAnalysis()
        await fake.waitForCancellation(requestIndex: 0)
        await task.value

        #expect(viewModel.state == .canceled)
        #expect(viewModel.inputText == "Long running local analysis")
        #expect(!viewModel.isRunning)
        #expect(!viewModel.canCancel)
    }

    @Test("Editing without a new request invalidates pending and completed analysis")
    func invalidateAnalysisOnSourceChange() async {
        let fake = FakeTextAnalyzer(ignoreCancellation: true)
        let editor = TextInspectorViewModel(analyzer: fake, initialText: "one two three four")
        let first = editor.analyze()
        await fake.waitForRequest(index: 0)
        editor.inputText = "one"
        await fake.waitForCancellation(requestIndex: 0)
        await fake.resume(requestIndex: 0, with: .success(Self.sampleResultA))
        await first.value
        #expect(editor.state == .idle)
        #expect(editor.lastResult == nil)

        let second = editor.analyze()
        await fake.waitForRequest(index: 1)
        editor.inputText = "two"
        await fake.resume(requestIndex: 1, with: .failure(TextAnalysisError.emptyInput))
        await second.value
        #expect(editor.state == .idle)

        let third = editor.analyze()
        await fake.waitForRequest(index: 2)
        await fake.resume(requestIndex: 2, with: .success(Self.sampleResultA))
        await third.value
        #expect(editor.displayedResult == Self.sampleResultA)
        editor.updateSelection([NSRange(location: 0, length: 2)])
        #expect(editor.state == .idle)
        #expect(editor.lastResult == nil)
    }

    @Test("Native selection and undo stay synchronized with the editor")
    func nativeSelectionAndUndo() {
        final class TestTextView: NSTextView {
            let history = UndoManager()
            override var undoManager: UndoManager? { history }
        }
        let editor = TextInspectorViewModel(initialText: "one two three")
        let view = TestTextView(frame: .zero)
        view.allowsUndo = true
        view.history.groupsByEvent = false
        view.string = editor.inputText
        let coordinator = InspectorEditor.Coordinator(editor: editor)
        view.delegate = coordinator
        view.textStorage?.delegate = coordinator
        editor.textView = view
        defer { view.delegate = nil }
        view.setSelectedRange(NSRange(location: 4, length: 3))
        #expect(editor.targetText == "two")
        view.history.beginUndoGrouping()
        #expect(editor.replaceTarget(with: "middle", at: editor.sourceRevision))
        view.history.endUndoGrouping()
        #expect(editor.inputText == "one middle three")
        #expect(view.history.canUndo)
        view.history.undo()
        #expect(editor.inputText == "one two three")
        #expect(view.string == editor.inputText)
        withExtendedLifetime(coordinator) {}
    }

    @Test("Stale result finishing after a newer request cannot overwrite newer result")
    func staleResultDoesNotOverwriteNewerResult() async {
        let fake = FakeTextAnalyzer(ignoreCancellation: true)
        let viewModel = TextInspectorViewModel(analyzer: fake)

        viewModel.inputText = "First request"
        let firstTask = viewModel.analyze()
        await fake.waitForRequest(index: 0)
        #expect(viewModel.state == .running)

        viewModel.inputText = "Second request"
        let secondTask = viewModel.analyze()
        await fake.waitForRequest(index: 1)
        await fake.waitForCancellation(requestIndex: 0)

        await fake.resume(requestIndex: 1, with: .success(Self.sampleResultB))
        await secondTask.value
        #expect(viewModel.state == .completed(Self.sampleResultB))
        #expect(viewModel.lastResult == Self.sampleResultB)

        // Simulate request #1 completing late despite cancellation.
        await fake.resume(requestIndex: 0, with: .success(Self.sampleResultA))
        await firstTask.value

        #expect(viewModel.state == .completed(Self.sampleResultB))
        #expect(viewModel.lastResult == Self.sampleResultB)
        #expect(viewModel.displayedResult == Self.sampleResultB)
    }

    @Test("Stale error finishing after a newer request cannot overwrite newer result")
    func staleErrorDoesNotOverwriteNewerResult() async {
        let fake = FakeTextAnalyzer(ignoreCancellation: true)
        let viewModel = TextInspectorViewModel(analyzer: fake)

        viewModel.inputText = "First request"
        let firstTask = viewModel.analyze()
        await fake.waitForRequest(index: 0)

        viewModel.inputText = "Second request"
        let secondTask = viewModel.analyze()
        await fake.waitForRequest(index: 1)
        await fake.waitForCancellation(requestIndex: 0)

        await fake.resume(requestIndex: 1, with: .success(Self.sampleResultB))
        await secondTask.value
        #expect(viewModel.state == .completed(Self.sampleResultB))

        await fake.resume(
            requestIndex: 0,
            with: .failure(TextAnalysisError.invalidConfiguration("Stale failure"))
        )
        await firstTask.value

        #expect(viewModel.state == .completed(Self.sampleResultB))
        #expect(viewModel.lastResult == Self.sampleResultB)
    }

    @Test("Closing a window cancels its in-flight analysis")
    func windowCloseCancelsActiveWork() async {
        let fake = FakeTextAnalyzer()
        let viewModel = TextInspectorViewModel(analyzer: fake)
        viewModel.inputText = "Analyze before closing window"

        let task = viewModel.analyze()
        await fake.waitForRequest(index: 0)
        #expect(viewModel.state == .running)

        viewModel.onWindowDisappear()
        await fake.waitForCancellation(requestIndex: 0)
        await task.value

        #expect(viewModel.state == .canceled)
        #expect(!viewModel.isRunning)
    }

    @Test("Independent windows own isolated state and cancellation")
    func independentWindowInstances() async {
        let fakeA = FakeTextAnalyzer()
        let fakeB = FakeTextAnalyzer()
        let windowA = TextInspectorViewModel(analyzer: fakeA)
        let windowB = TextInspectorViewModel(analyzer: fakeB)

        windowA.inputText = "Window A text"
        windowB.inputText = "Window B text"

        let taskA = windowA.analyze()
        let taskB = windowB.analyze()
        await fakeA.waitForRequest(index: 0)
        await fakeB.waitForRequest(index: 0)

        windowA.onWindowDisappear()
        await fakeA.waitForCancellation(requestIndex: 0)
        await taskA.value

        #expect(windowA.state == .canceled)
        #expect(windowB.state == .running)

        await fakeB.resume(requestIndex: 0, with: .success(Self.sampleResultB))
        await taskB.value

        #expect(windowB.state == .completed(Self.sampleResultB))
        #expect(windowA.state == .canceled)
        #expect(windowA.inputText == "Window A text")
        #expect(windowB.inputText == "Window B text")
    }

    @Test("loadSampleText populates input and resets stale state cleanly")
    func loadSampleTextPopulatesAndResetsState() async {
        let fake = FakeTextAnalyzer()
        let viewModel = TextInspectorViewModel(
            analyzer: fake,
            sampleTextLoader: { "Loaded deterministic sample text." }
        )
        viewModel.inputText = "Old text"
        let task = viewModel.analyze()
        await fake.waitForRequest(index: 0)
        await fake.resume(requestIndex: 0, with: .success(Self.sampleResultA))
        await task.value
        #expect(viewModel.state == .completed(Self.sampleResultA))

        viewModel.loadSampleText()

        #expect(viewModel.inputText == "Loaded deterministic sample text.")
        #expect(viewModel.state == .idle)
        #expect(viewModel.lastResult == nil)
    }

    @Test("loadSampleText preserves existing input when sample resource is unavailable")
    func loadSampleTextMissingPreservesExistingInput() {
        let fake = FakeTextAnalyzer()
        let viewModel = TextInspectorViewModel(
            analyzer: fake,
            initialText: "Keep my draft safe",
            sampleTextLoader: { nil }
        )

        viewModel.loadSampleText()

        #expect(viewModel.inputText == "Keep my draft safe")
        if case .failed(let message) = viewModel.state {
            #expect(!message.isEmpty)
        } else {
            Issue.record("Expected failed state when sample loader returns nil, got \(viewModel.state)")
        }
    }

    @Test("Clear cancels running work and resets state")
    func clearResetsEverything() async {
        let fake = FakeTextAnalyzer()
        let viewModel = TextInspectorViewModel(analyzer: fake)
        viewModel.inputText = "Draft text"

        let task = viewModel.analyze()
        await fake.waitForRequest(index: 0)

        viewModel.clear()
        await fake.waitForCancellation(requestIndex: 0)
        await task.value

        #expect(viewModel.inputText.isEmpty)
        #expect(viewModel.state == .idle)
        #expect(viewModel.lastResult == nil)
    }

    @Test("Desktop lifecycle keeps app running after closing last window and limits activation override")
    func desktopLifecyclePolicy() {
        #expect(AppDelegate.terminatesAfterLastWindowClosed == false)
        #expect(AppDelegate.shouldForceForegroundActivation(bundleURL: URL(fileURLWithPath: "/Applications/Sample.app")) == false)
        #expect(AppDelegate.shouldForceForegroundActivation(bundleURL: URL(fileURLWithPath: "/tmp/build/debug")) == true)
    }

    @Test("ReadingTimeFormatter formats English and German durations cleanly")
    func readingTimeFormatting() {
        let english = Locale(identifier: "en")
        let german = Locale(identifier: "de")

        #expect(ReadingTimeFormatter.format(seconds: 0, locale: english) == "0 sec")
        #expect(ReadingTimeFormatter.format(seconds: 35, locale: english) == "< 1 min")
        #expect(ReadingTimeFormatter.format(seconds: 120, locale: english) == "2 min")
        #expect(ReadingTimeFormatter.format(seconds: 145, locale: english) == "2 min 25 sec")

        #expect(ReadingTimeFormatter.format(seconds: 0, locale: german) == "0 Sek.")
        #expect(ReadingTimeFormatter.format(seconds: 35, locale: german) == "< 1 Min.")
        #expect(ReadingTimeFormatter.format(seconds: 145, locale: german) == "2 Min. 25 Sek.")
    }

    @Test("Localization catalog resolves distinct English and German UI strings")
    func localizationCatalogResolvesEnglishAndGerman() {
        let english = Locale(identifier: "en")
        let german = Locale(identifier: "de")

        let enAnalyze = InspectorResources.string("inspector.action.analyze", locale: english)
        let deAnalyze = InspectorResources.string("inspector.action.analyze", locale: german)
        #expect(enAnalyze == "Analyze")
        #expect(deAnalyze == "Text analysieren")
        #expect(deAnalyze.count > enAnalyze.count)

        let enReadingTime = InspectorResources.string("inspector.metric.readingTime", locale: english)
        let deReadingTime = InspectorResources.string("inspector.metric.readingTime", locale: german)
        #expect(enReadingTime == "Reading Time")
        #expect(deReadingTime == "Geschätzte Lesezeit")
        #expect(deReadingTime.count > enReadingTime.count)

        let enRepeated = InspectorResources.string("inspector.repeatedWords.title", locale: english)
        let deRepeated = InspectorResources.string("inspector.repeatedWords.title", locale: german)
        #expect(enRepeated == "Repeated Words")
        #expect(deRepeated == "Häufig wiederholte Wörter")
    }

    @Test("InspectorResources resolves UI bundle strictly inside Contents/Resources for packaged apps")
    func packagedAppLocalizationBundleLookup() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InspectorResourcesTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fakeApp = tempDir.appendingPathComponent("Fixture.app", isDirectory: true)
        let resourcesDir = fakeApp
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
        let nestedBundle = resourcesDir.appendingPathComponent("\(InspectorResources.bundleName).bundle", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedBundle, withIntermediateDirectories: true)

        let sourceCatalog = try #require(
            InspectorResources.bundle.url(forResource: "Localizable", withExtension: "xcstrings")
        )
        try FileManager.default.copyItem(
            at: sourceCatalog,
            to: nestedBundle.appendingPathComponent("Localizable.xcstrings")
        )

        let fakeMainBundle = try #require(Bundle(url: fakeApp))
        var fallbackInvoked = false
        let located = InspectorResources.locateBundle(mainBundle: fakeMainBundle) {
            fallbackInvoked = true
            return nil
        }

        #expect(!fallbackInvoked)
        let resolvedBundle = try #require(located)
        #expect(resolvedBundle.bundleURL.standardizedFileURL == nestedBundle.standardizedFileURL)
        #expect(
            InspectorResources.string(
                "inspector.action.analyze",
                locale: Locale(identifier: "de"),
                bundle: resolvedBundle
            ) == "Text analysieren"
        )
    }

    @Test("Real LocalTextAnalyzer integrates cleanly with DesktopResourceGuide sample text")
    func realAnalyzerAndSampleGuideIntegration() async {
        let viewModel = TextInspectorViewModel(analyzer: LocalTextAnalyzer())
        viewModel.loadSampleText()

        #expect(!viewModel.inputText.isEmpty)
        #expect(viewModel.state == .idle)
        #expect(viewModel.canAnalyze)

        let task = viewModel.analyze()
        await task.value

        if case .completed(let result) = viewModel.state {
            #expect(result.wordCount > 0)
            #expect(result.characterCount == viewModel.inputText.count)
            #expect(result.lineCount >= 1)
            #expect(result.estimatedReadingTimeSeconds >= 1)
        } else {
            Issue.record("Expected completed state from real LocalTextAnalyzer, got \(viewModel.state)")
        }
    }

    @Test("Wave 4 InspectorActionExtending extension point wires cleanly into ContentView")
    func actionExtensionPointWiresCleanly() {
        struct StubActionExtension: InspectorActionExtending {
            let title = "Stub Action"
            func makeAccessoryView(editor: TextInspectorViewModel) -> some View {
                Text(title)
            }
        }

        let viewModel = TextInspectorViewModel(analyzer: FakeTextAnalyzer())
        let defaultView = ContentView(viewModel: viewModel)
        let extendedView = ContentView(viewModel: viewModel, actionExtension: StubActionExtension())
        let scene = InspectorWindowScene(analyzer: FakeTextAnalyzer(), actionExtension: StubActionExtension())

        _ = defaultView.body
        _ = extendedView.body
        _ = scene.body
    }
}
