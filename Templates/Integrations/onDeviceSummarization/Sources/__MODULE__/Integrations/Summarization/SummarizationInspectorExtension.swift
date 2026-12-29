import __MODULE__Core
import SwiftUI

@MainActor
public struct SummarizationInspectorExtension: InspectorActionExtending {
    public let title: String = "On-Device Summarization"
    private let summarizer: any TextSummarizing

    public init(summarizer: any TextSummarizing = FoundationModelsSummarizer()) {
        self.summarizer = summarizer
    }

    func makeAccessoryView(editor: TextInspectorViewModel) -> some View {
        SummarizationAccessoryView(summarizer: summarizer, editor: editor)
    }
}

private struct SummarizationAccessoryView: View {
    let editor: TextInspectorViewModel

    @State private var viewModel: SummarizationViewModel

    @Environment(\.colorSchemeContrast) private var systemContrast
    @Environment(\.locale) private var locale

    init(summarizer: any TextSummarizing, editor: TextInspectorViewModel) {
        self.editor = editor
        _viewModel = State(initialValue: SummarizationViewModel(summarizer: summarizer))
    }

    private var hasSelection: Bool { !editor.selection.isEmpty }

    private var borderColor: Color {
        systemContrast == .increased
            ? Color.primary.opacity(0.6)
            : Color(nsColor: .separatorColor)
    }

    private var borderWidth: CGFloat {
        systemContrast == .increased ? 1.5 : 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !viewModel.isAvailable {
                unavailableView
            } else {
                availableControlsView
            }
        }
        .onAppear {
            viewModel.refreshAvailability(for: locale)
        }
        .onChange(of: locale) { _, newLocale in
            viewModel.refreshAvailability(for: newLocale)
        }
        .onDisappear {
            viewModel.onDisappear()
        }
    }

    private var unavailableView: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Unavailable on this Mac", systemImage: "info.circle")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)

            Text(viewModel.availability.userMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .overlay(cardBorder)
        .accessibilityElement(children: .combine)
    }

    private var availableControlsView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                "Runs locally on this Mac only. Nothing is sent off-device or saved to model history. Review any draft before applying."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if editor.selection.count > 1 {
                Text("Select a single passage to summarize.")
                    .font(.caption)
            } else if viewModel.configuration.isBelowRecommendedMinimum(editor.targetText) {
                Text(
                    "Short input: entering at least \(viewModel.configuration.minimumInputCharacters) characters typically produces a more useful summary."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    viewModel.summarize(editor: editor, locale: locale)
                } label: {
                    Label(
                        hasSelection ? "Summarize Selection Locally" : "Summarize Full Input Locally",
                        systemImage: "text.alignleft"
                    )
                }
                .buttonStyle(.borderedProminent)
                .disabled(!viewModel.canSummarize(text: editor.targetText))
                .accessibilityLabel(
                    hasSelection ? "Summarize selected text locally" : "Summarize full input locally"
                )
                .accessibilityHint(
                    "Generates an on-device summary draft for review without modifying your text."
                )

                if viewModel.isRunning {
                    Button("Cancel") {
                        viewModel.cancel()
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Cancel summarization")
                    .accessibilityHint("Stops the in-progress local summary.")
                }
            }

            switch viewModel.state {
            case .idle:
                EmptyView()
            case .running:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Generating local summary...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            case .canceled:
                Text("Summarization canceled. Your text was not modified.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .failed(let message):
                VStack(alignment: .leading, spacing: 6) {
                    Label("Summarization Failed", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.red)
                    Text(message)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(
                            systemContrast == .increased ? Color.red : Color.red.opacity(0.45),
                            lineWidth: borderWidth
                        )
                )
                .accessibilityElement(children: .combine)
            case .proposed(let proposal):
                proposalReviewCard(proposal)
            }
        }
    }

    private func proposalReviewCard(_ proposal: SummaryProposal) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Review Summary")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            Text(proposal.summaryText)
                .font(.body)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Proposed summary")
                .accessibilityValue(proposal.summaryText)

            if proposal.truncatedOutput {
                Text(
                    "Output was trimmed to \(viewModel.configuration.maximumOutputCharacters.formatted()) characters."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }

            Text("Your editor text has not changed yet. Apply this draft or dismiss it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    proposalActionButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    proposalActionButtons
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .overlay(cardBorder)
    }

    @ViewBuilder
    private var proposalActionButtons: some View {
        Button(hasSelection ? "Prepend to Selection" : "Prepend to Input") {
            viewModel.applyProposal(to: editor, mode: .prependSummary)
        }
        .buttonStyle(.borderedProminent)
        .accessibilityHint("Inserts the reviewed summary before the chosen text.")

        Button(hasSelection ? "Replace Selection" : "Replace Input") {
            viewModel.applyProposal(to: editor, mode: .replaceWithSummary)
        }
        .buttonStyle(.bordered)
        .accessibilityHint("Replaces the chosen text with the reviewed summary.")

        Button("Dismiss") {
            viewModel.dismissProposal()
        }
        .buttonStyle(.bordered)
        .accessibilityHint("Discards the draft summary without modifying your editor text.")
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
