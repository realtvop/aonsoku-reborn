import Perception
import SwiftUI

// What a Mac sheet has where the iPad's has a navigation bar and detents. A
// navigation stack in a Mac sheet draws its title and leaves out the buttons,
// or puts them below the page.

/// A list sheet as large as an iPad's, as far as the window has room for it.
/// By itself it would be as large as its content asks for, which for a list is
/// next to nothing, and Esc would not press the close button in its bar.
struct MacListSheet: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content
            .frame(width: 540)
            .frame(minHeight: 320, idealHeight: 620)
            .background {
                Button("") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .hidden()
            }
    }
}

/// A sheet's title between its buttons.
struct MacSheetBar<Actions: View>: ViewModifier {
    let title: String
    let close: AppSheetClosePlacement
    let action: () -> Void
    @ViewBuilder let actions: () -> Actions

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content.macSheetBar {
                WithPerceptionTracking {
                    ZStack {
                        Text(title)
                            .font(.headline)
                            .lineLimit(1)
                            .padding(.horizontal, 48)
                            .accessibilityAddTraits(.isHeader)
                        HStack(spacing: 8) {
                            if close != .trailing { AppCloseButton(action: action) }
                            Spacer(minLength: 0)
                            actions()
                            if close == .trailing { AppCloseButton(action: action) }
                        }
                        .buttonStyle(MacSheetBarButtonStyle())
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 64)
                }
            }
        }
    }
}

/// A round glass button, as tall as the window toolbar's.
private struct MacSheetBarButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label
                .labelStyle(.iconOnly)
                .frame(width: 17, height: 17)
        }
        .appGlassButtonStyle()
        .appCircularButtonBorder()
        .controlSize(.extraLarge)
    }
}

/// A search field that is always shown below a sheet's title.
struct MacSheetSearchField: ViewModifier {
    @Binding var text: String
    let prompt: String

    func body(content: Content) -> some View {
        content.macSheetBar {
            MacSearchField(text: $text, prompt: prompt)
                .frame(height: 36)
                .appInteractiveGlass(in: .capsule)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
        }
    }
}

private extension View {
    /// Stays above what the sheet scrolls, which fades out under it.
    @ViewBuilder
    func macSheetBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(macOS 26, *) {
            safeAreaBar(edge: .top, spacing: 0, content: bar)
                .scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            safeAreaInset(edge: .top, spacing: 0) { bar().background(.bar) }
        }
    }
}
