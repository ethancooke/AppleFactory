import SwiftUI

@MainActor
protocol InspectorActionExtending: Sendable {
    associatedtype AccessoryView: View
    var title: String { get }
    @ViewBuilder
    func makeAccessoryView(editor: TextInspectorViewModel) -> AccessoryView
}

@MainActor
struct EmptyInspectorActionExtension: InspectorActionExtending {
    let title = ""

    func makeAccessoryView(editor: TextInspectorViewModel) -> some View {
        EmptyView()
    }
}
