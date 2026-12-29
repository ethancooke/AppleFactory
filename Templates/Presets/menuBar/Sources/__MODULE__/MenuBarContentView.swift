import SwiftUI
import __MODULE__Core

struct MenuBarContentView: View {
    let viewModel: MenuBarViewModel

    private var textBinding: Binding<String> {
        Binding(
            get: { viewModel.text },
            set: { viewModel.updateText($0) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.identity.displayName)
                    .font(.headline)
                Text("Offline scratchpad. Nothing is read from the clipboard or saved.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: textBinding)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(nsColor: .textBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                    )
                    .accessibilityLabel("Scratchpad text")

                if viewModel.text.isEmpty {
                    Text("Type or paste text to count or clean up locally...")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(minHeight: 110, maxHeight: 150)

            if viewModel.wasTruncated {
                Text("Input trimmed to \(viewModel.maxCharacterCount) characters to keep the menu bar responsive.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                MetricReadout(label: "Words", value: viewModel.metrics.wordCount)
                MetricReadout(label: "Chars", value: viewModel.metrics.characterCount)
                MetricReadout(label: "Lines", value: viewModel.metrics.lineCount)
                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                Button("Trim") {
                    viewModel.applyTransform(.trimWhitespace)
                }
                .disabled(!viewModel.canClear)

                Button("UPPER") {
                    viewModel.applyTransform(.uppercase)
                }
                .disabled(!viewModel.canClear)

                Button("lower") {
                    viewModel.applyTransform(.lowercase)
                }
                .disabled(!viewModel.canClear)

                Spacer(minLength: 0)

                Button("Clear") {
                    viewModel.clear()
                }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(!viewModel.canClear)
            }
            .controlSize(.small)

            Divider()

            HStack {
                SettingsLink {
                    Text("Settings...")
                }
                .keyboardShortcut(",", modifiers: .command)

                Spacer()

                Button("Quit \(viewModel.identity.displayName)") {
                    viewModel.quit()
                }
                .keyboardShortcut("q", modifiers: .command)
            }
        }
        .padding(14)
        .frame(width: 320)
    }
}

private struct MetricReadout: View {
    let label: String
    let value: Int

    var body: some View {
        HStack(spacing: 4) {
            Text("\(value)")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value) \(label)")
    }
}
