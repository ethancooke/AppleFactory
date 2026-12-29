import AppKit
import SwiftUI
import __MODULE__Core

struct SettingsView: View {
    @Bindable var viewModel: MenuBarViewModel

    var body: some View {
        Form {
            Section("Menu Bar") {
                Picker("Status item display", selection: $viewModel.statusLabelStyle) {
                    Text("Icon only")
                        .tag(MenuBarStatusLabelStyle.iconOnly)
                    Text("Icon and word count")
                        .tag(MenuBarStatusLabelStyle.iconAndWordCount)
                }
                .pickerStyle(.radioGroup)
            }

            Section("Behavior & Privacy") {
                Text(
                    "\(viewModel.identity.displayName) runs locally on demand. It does not poll in the background, read the clipboard automatically, persist scratchpad text, or register a login item."
                )
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 380)
        .onAppear {
            // Accessory apps do not automatically come forward when opening a Settings window.
            NSApp.activate()
        }
    }
}
