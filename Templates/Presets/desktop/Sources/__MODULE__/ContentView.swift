import __MODULE__Core
import SwiftUI

private struct InspectorContrastOverrideKey: EnvironmentKey {
    static let defaultValue: ColorSchemeContrast? = nil
}

extension EnvironmentValues {
    var inspectorContrastOverride: ColorSchemeContrast? {
        get { self[InspectorContrastOverrideKey.self] }
        set { self[InspectorContrastOverrideKey.self] = newValue }
    }
}

struct ContentView<ActionExtension: InspectorActionExtending>: View {
    @Bindable var viewModel: TextInspectorViewModel
    private let actionExtension: ActionExtension

    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.inspectorContrastOverride) private var contrastOverride
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale

    init(
        viewModel: TextInspectorViewModel,
        actionExtension: ActionExtension
    ) {
        self.viewModel = viewModel
        self.actionExtension = actionExtension
    }

    private var effectiveContrast: ColorSchemeContrast {
        contrastOverride ?? systemContrast
    }

    private var borderColor: Color {
        effectiveContrast == .increased
            ? Color.primary.opacity(0.6)
            : Color(nsColor: .separatorColor)
    }

    private var borderWidth: CGFloat {
        effectiveContrast == .increased ? 1.5 : 1
    }

    private var metricMinimumWidth: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? 190 : 132
    }

    private func localized(_ key: String) -> String {
        InspectorResources.string(key, locale: locale)
    }

    var body: some View {
        GeometryReader { geometry in
            let useSideBySide = geometry.size.width >= 680 && !dynamicTypeSize.isAccessibilitySize
            Group {
                if useSideBySide {
                    HSplitView {
                        editorPane
                            .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                        inspectorPane
                            .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    VSplitView {
                        editorPane
                            .frame(maxWidth: .infinity, minHeight: 190, maxHeight: .infinity)
                        inspectorPane
                            .frame(maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 400, minHeight: 420)
        .focusedSceneValue(
            \.inspectorActions,
            InspectorWindowActions(
                canAnalyze: viewModel.canAnalyze,
                canCancel: viewModel.canCancel,
                canClear: viewModel.canClear,
                analyze: { viewModel.analyze() },
                cancel: { viewModel.cancelAnalysis() },
                loadSample: { viewModel.loadSampleText() },
                clear: { viewModel.clear() }
            )
        )
        .onDisappear {
            viewModel.onWindowDisappear()
        }
    }

    private var editorPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(localized("inspector.editor.title"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 8)

                Text(localized("inspector.editor.limitNote"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
            }

            InspectorEditor(editor: viewModel)
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(borderColor, lineWidth: borderWidth)
                )
                .accessibilityLabel(localized("inspector.editor.accessibilityLabel"))
                .accessibilityHint(localized("inspector.editor.accessibilityHint"))

            editorActionBar
        }
        .padding(16)
    }

    private var editorActionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                primaryActionButtons
                Spacer(minLength: 8)
                secondaryActionButtons
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    primaryActionButtons
                }
                HStack(spacing: 8) {
                    secondaryActionButtons
                }
            }
        }
    }

    @ViewBuilder
    private var primaryActionButtons: some View {
        Button {
            viewModel.analyze()
        } label: {
            Label(localized("inspector.action.analyze"), systemImage: "doc.text.magnifyingglass")
        }
        .buttonStyle(.borderedProminent)
        .disabled(!viewModel.canAnalyze)
        .accessibilityHint(localized("inspector.action.analyze.hint"))

        if viewModel.isRunning {
            Button(localized("inspector.action.cancel")) {
                viewModel.cancelAnalysis()
            }
            .buttonStyle(.bordered)
            .keyboardShortcut(.cancelAction)
            .accessibilityHint(localized("inspector.action.cancel.hint"))
        }
    }

    @ViewBuilder
    private var secondaryActionButtons: some View {
        Button(localized("inspector.action.loadSample")) {
            viewModel.loadSampleText()
        }
        .buttonStyle(.bordered)
        .accessibilityHint(localized("inspector.action.loadSample.hint"))

        Button(localized("inspector.action.clear")) {
            viewModel.clear()
        }
        .buttonStyle(.bordered)
        .disabled(!viewModel.canClear)
        .accessibilityHint(localized("inspector.action.clear.hint"))
    }

    private var inspectorPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch viewModel.state {
                case .idle:
                    idleStateView
                case .running:
                    runningStateView
                case .canceled:
                    canceledStateView
                case .failed(let message):
                    failedStateView(message: message)
                case .completed(let result):
                    completedResultsView(result: result)
                }

                extensionAccessorySection
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var idleStateView: some View {
        ContentUnavailableView {
            Label(localized("inspector.empty.title"), systemImage: "doc.text.magnifyingglass")
        } description: {
            Text(localized("inspector.empty.description"))
                .fixedSize(horizontal: false, vertical: true)
        } actions: {
            Button(localized("inspector.action.loadSample")) {
                viewModel.loadSampleText()
            }
            .buttonStyle(.bordered)
            .accessibilityHint(localized("inspector.action.loadSample.hint"))

            if viewModel.canAnalyze {
                Button(localized("inspector.action.analyze")) {
                    viewModel.analyze()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityHint(localized("inspector.action.analyze.hint"))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    private var runningStateView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.regular)

                VStack(alignment: .leading, spacing: 4) {
                    Text(localized("inspector.running.title"))
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)

                    Text(localized("inspector.running.description"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button(localized("inspector.action.cancel")) {
                viewModel.cancelAnalysis()
            }
            .buttonStyle(.bordered)
            .accessibilityHint(localized("inspector.action.cancel.hint"))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .overlay(cardBorder)
        .accessibilityElement(children: .contain)
    }

    private var canceledStateView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(localized("inspector.canceled.title"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            } icon: {
                Image(systemName: "xmark.circle")
                    .foregroundStyle(.secondary)
            }

            Text(localized("inspector.canceled.description"))
                .font(.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if viewModel.hasNonBlankInput {
                Button(localized("inspector.action.retry")) {
                    viewModel.retry()
                }
                .buttonStyle(.borderedProminent)
                .accessibilityHint(localized("inspector.action.retry.hint"))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    private func failedStateView(message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(localized("inspector.error.title"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }

            Text(message)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)

            Text(localized("inspector.error.inputPreserved"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button(localized("inspector.action.retry")) {
                viewModel.retry()
            }
            .buttonStyle(.borderedProminent)
            .accessibilityHint(localized("inspector.action.retry.hint"))
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(effectiveContrast == .increased ? Color.red : Color.red.opacity(0.45), lineWidth: borderWidth)
        )
    }

    private func completedResultsView(result: TextAnalysisResult) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(localized("inspector.results.title"))
                .font(.headline)
                .accessibilityAddTraits(.isHeader)

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: metricMinimumWidth), spacing: 12)],
                alignment: .leading,
                spacing: 12
            ) {
                metricCard(
                    title: localized("inspector.metric.words"),
                    value: result.wordCount.formatted()
                )
                metricCard(
                    title: localized("inspector.metric.characters"),
                    value: result.characterCount.formatted()
                )
                metricCard(
                    title: localized("inspector.metric.lines"),
                    value: result.lineCount.formatted()
                )
                metricCard(
                    title: localized("inspector.metric.readingTime"),
                    value: ReadingTimeFormatter.format(
                        seconds: result.estimatedReadingTimeSeconds,
                        locale: locale
                    )
                )
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text(localized("inspector.repeatedWords.title"))
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                if result.repeatedWords.isEmpty {
                    Text(localized("inspector.repeatedWords.empty"))
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(result.repeatedWords) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(entry.word)
                                    .font(.body)
                                    .fixedSize(horizontal: false, vertical: true)

                                Spacer(minLength: 8)

                                Text(entry.count.formatted())
                                    .font(.body.monospacedDigit().weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(cardBackground)
                            .overlay(cardBorder)
                            .accessibilityElement(children: .combine)
                            .accessibilityLabel(entry.word)
                            .accessibilityValue(entry.count.formatted())
                        }
                    }
                }
            }
        }
    }

    private func metricCard(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
        .background(cardBackground)
        .overlay(cardBorder)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    @ViewBuilder
    private var extensionAccessorySection: some View {
        if !actionExtension.title.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text(actionExtension.title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)

                actionExtension.makeAccessoryView(editor: viewModel)
            }
        } else {
            actionExtension.makeAccessoryView(editor: viewModel)
        }
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .stroke(borderColor, lineWidth: borderWidth)
    }
}

extension ContentView where ActionExtension == EmptyInspectorActionExtension {
    init(viewModel: TextInspectorViewModel) {
        self.viewModel = viewModel
        self.actionExtension = EmptyInspectorActionExtension()
    }
}

// NSTextView provides selection notifications and native undo on macOS 14.
struct InspectorEditor: NSViewRepresentable {
    let editor: TextInspectorViewModel

    func makeCoordinator() -> Coordinator {
        Coordinator(editor: editor)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = .preferredFont(forTextStyle: .body)
        textView.drawsBackground = false
        textView.string = editor.inputText
        if !editor.selection.isEmpty {
            textView.selectedRanges = editor.selection.map(NSValue.init(range:))
        }
        textView.delegate = context.coordinator
        textView.textStorage?.delegate = context.coordinator
        editor.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView,
              !textView.string.utf8.elementsEqual(editor.inputText.utf8) else { return }
        textView.delegate = nil
        textView.textStorage?.delegate = nil
        textView.string = editor.inputText
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.delegate = context.coordinator
        textView.textStorage?.delegate = context.coordinator
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        let editor: TextInspectorViewModel

        init(editor: TextInspectorViewModel) {
            self.editor = editor
        }

        func textStorage(
            _ textStorage: NSTextStorage,
            didProcessEditing editedMask: NSTextStorageEditActions,
            range editedRange: NSRange,
            changeInLength delta: Int
        ) {
            // Undo may change storage without delivering textDidChange synchronously.
            guard editedMask.contains(.editedCharacters) else { return }
            editor.inputText = textStorage.string
        }

        func textDidChange(_ notification: Notification) {
            textViewDidChangeSelection(notification)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            editor.updateSelection(view.selectedRanges.map(\.rangeValue))
        }
    }
}
