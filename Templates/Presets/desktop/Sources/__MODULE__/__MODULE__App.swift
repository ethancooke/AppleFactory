import __MODULE__Core
import SwiftUI

struct InspectorWindowActions {
    let canAnalyze: Bool
    let canCancel: Bool
    let canClear: Bool
    let analyze: () -> Void
    let cancel: () -> Void
    let loadSample: () -> Void
    let clear: () -> Void
}

private struct InspectorWindowActionsKey: FocusedValueKey {
    typealias Value = InspectorWindowActions
}

extension FocusedValues {
    var inspectorActions: InspectorWindowActions? {
        get { self[InspectorWindowActionsKey.self] }
        set { self[InspectorWindowActionsKey.self] = newValue }
    }
}

struct InspectorCommands: Commands {
    @FocusedValue(\.inspectorActions) private var actions

    var body: some Commands {
        CommandMenu(InspectorResources.string("menu.inspector")) {
            Button(InspectorResources.string("inspector.action.analyze")) {
                actions?.analyze()
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(actions?.canAnalyze != true)

            Button(InspectorResources.string("inspector.action.cancel")) {
                actions?.cancel()
            }
            .keyboardShortcut(".", modifiers: .command)
            .disabled(actions?.canCancel != true)

            Divider()

            Button(InspectorResources.string("inspector.action.loadSample")) {
                actions?.loadSample()
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(actions == nil)

            Button(InspectorResources.string("inspector.action.clear")) {
                actions?.clear()
            }
            .keyboardShortcut(.delete, modifiers: [.command, .shift])
            .disabled(actions?.canClear != true)
        }
    }
}

struct InspectorWindowScene<ActionExtension: InspectorActionExtending>: View {
    @State private var viewModel: TextInspectorViewModel
    private let actionExtension: ActionExtension

    init(
        analyzer: any TextAnalyzing = LocalTextAnalyzer(),
        actionExtension: ActionExtension
    ) {
        _viewModel = State(initialValue: TextInspectorViewModel(analyzer: analyzer))
        self.actionExtension = actionExtension
    }

    var body: some View {
        ContentView(viewModel: viewModel, actionExtension: actionExtension)
    }
}

extension InspectorWindowScene where ActionExtension == EmptyInspectorActionExtension {
    init(analyzer: any TextAnalyzing = LocalTextAnalyzer()) {
        _viewModel = State(initialValue: TextInspectorViewModel(analyzer: analyzer))
        self.actionExtension = EmptyInspectorActionExtension()
    }
}

@main
struct __MODULE__App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("__DISPLAY_NAME_SWIFT__") {
            InspectorWindowScene(actionExtension: makeDefaultInspectorExtension())
        }
        .defaultSize(width: 900, height: 600)
        .commands {
            InspectorCommands()
        }
    }
}
