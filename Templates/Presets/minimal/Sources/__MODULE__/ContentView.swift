import __MODULE__Core
import SwiftUI

struct ContentView: View {
    let identity: AppIdentity

    var body: some View {
        VStack(spacing: 12) {
            Text(identity.displayName)
                .font(.title2.weight(.semibold))

            Text(identity.summary)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(minWidth: 420, minHeight: 280)
        .padding(32)
    }
}
