import SwiftUI
import __MODULE__Core

@main
struct __MODULE__App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var viewModel = MenuBarViewModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(viewModel: viewModel)
        } label: {
            MenuBarStatusLabel(viewModel: viewModel)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(viewModel: viewModel)
        }
    }
}

private struct MenuBarStatusLabel: View {
    let viewModel: MenuBarViewModel

    var body: some View {
        if let badge = viewModel.statusLabelText {
            Label(badge, systemImage: "text.bubble")
                .labelStyle(.titleAndIcon)
                .accessibilityLabel(viewModel.statusAccessibilityLabel)
        } else {
            Label(viewModel.statusAccessibilityLabel, systemImage: "text.bubble")
                .labelStyle(.iconOnly)
        }
    }
}
