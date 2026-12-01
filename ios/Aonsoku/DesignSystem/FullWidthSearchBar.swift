import AonsokuKit
import Perception
import SwiftUI

/// Full-width search field used on iPadOS regular-width layouts, and on the
/// Mac's Search page, instead of the compact navigation bar search pill.
struct FullWidthSearchBar: View {
    @Binding var text: String
    let prompt: String
    /// The Search page's field, which a search command focuses.
    var takesFocusRequests = false
    /// Centers the field in a dedicated toolbar row when one is available.
    var toolbarRowHeight: CGFloat? = nil
    var onSubmit: () -> Void = {}

    @FocusState private var isFocused: Bool
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.medium))
                    .themeForeground(.mutedForeground)
                TextField(prompt, text: $text)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .autocorrectionDisabled()
                    .appAutocapitalization(.never)
                    .submitLabel(.search)
                    .onSubmit(onSubmit)
                    .accessibilityLabel(prompt)
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .themeForeground(.mutedForeground)
                            .contentShape([.interaction, .hoverEffect], Circle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel(t("generic.clear"))
                    .help(t("generic.clear"))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.capsule)
            .onTapGesture {
                isFocused = true
            }
            .appInteractiveGlass(in: .capsule)
            .pageMargins()
            .padding(.top, toolbarRowHeight == nil ? 8 : 0)
            .padding(.bottom, toolbarRowHeight == nil ? 12 : 0)
            .frame(minHeight: toolbarRowHeight, alignment: .center)
            .task(id: router.searchFocusRequests) {
                if takesFocusRequests, router.takeSearchFocusRequest() { isFocused = true }
            }
        }
    }
}
