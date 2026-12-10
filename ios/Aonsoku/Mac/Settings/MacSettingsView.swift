import AonsokuKit
import Perception
import SwiftUI

/// Native macOS grouped settings form without web-theme background overrides.
struct MacSettingsForm<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        WithPerceptionTracking {
            Form {
                content
            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// A native grouped-form toggle with an optional explanatory subtitle.
struct MacSettingsToggle: View {
    let title: String
    var info: String?
    @Binding var isOn: Bool

    var body: some View {
        WithPerceptionTracking {
            Toggle(isOn: $isOn) {
                Text(title)
                if let info {
                    Text(info)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
