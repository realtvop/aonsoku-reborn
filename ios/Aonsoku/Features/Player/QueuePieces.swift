import AonsokuKit
import Perception
import SwiftUI

/// Shared titles for pinned history/upcoming headers and the user/context
/// boundary. Pinned headers use the same completely solid backdrop over the scrolling rows.
struct QueueSectionHeader<Actions: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder let actions: Actions

    var body: some View {
        WithPerceptionTracking {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .displayFont(.inline)
                        .foregroundStyle(.white)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                    }
                }
                Spacer()
                actions
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .buttonStyle(.touchFeedback)
            }
        }
    }
}

/// Shuffle and Repeat, as toggles at the top of what plays next.
struct QueueModeButtons: View {
    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 10) {
                QueueModeToggle(
                    title: t("shortcuts.playback.shuffle"),
                    systemImage: "shuffle",
                    isOn: player.isShuffleActive,
                    hint: t(player.isShuffleActive ? "player.tooltips.shuffle.disable" : "player.tooltips.shuffle.enable")
                ) {
                    player.toggleShuffle()
                }
                QueueModeToggle(
                    title: t("shortcuts.playback.repeat"),
                    systemImage: player.repeatMode == .one ? "repeat.1" : "repeat",
                    isOn: player.repeatMode != .off,
                    hint: t(repeatHintKey)
                ) {
                    player.cycleRepeat()
                }
            }
            .padding(.vertical, 4)
        }
    }

    private var repeatHintKey: String {
        switch player.repeatMode {
        case .off: "player.tooltips.repeat.enable"
        case .all: "player.tooltips.repeat.enableOne"
        case .one: "player.tooltips.repeat.disable"
        }
    }
}

private struct QueueModeToggle: View {
    let title: String
    let systemImage: String
    let isOn: Bool
    let hint: String
    let action: () -> Void
    @State private var feedback = 0

    var body: some View {
        WithPerceptionTracking {
            Button {
                feedback += 1
                action()
            } label: {
                Label(title, systemImage: systemImage)
                    .font(.subheadline.weight(.semibold))
                    .appSymbolTransition()
                    .foregroundStyle(isOn ? .black : .white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(minWidth: 120)
                    .background(.white.opacity(isOn ? 0.92 : 0.12), in: .capsule)
                    .contentShape([.interaction, .hoverEffect], Capsule())
            }
            .buttonStyle(.pressable)
            .hoverEffect(.highlight)
            .accessibilityAddTraits(isOn ? .isSelected : [])
            .accessibilityHint(hint)
            .help(hint)
            .animation(.smooth(duration: 0.25), value: isOn)
            .haptic(.selection, trigger: feedback)
        }
    }
}

struct QueueModeNote: View {
    let title: String
    let systemImage: String

    var body: some View {
        WithPerceptionTracking {
            Label(title, systemImage: systemImage)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white.opacity(0.5))
                .frame(maxWidth: .infinity)
        }
    }
}
