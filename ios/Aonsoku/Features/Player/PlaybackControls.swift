import AonsokuKit
import Perception
import SwiftUI

// MARK: - Transport

/// Previous, Play/Pause and Next, as large symbols that light a circle
/// while pressed.
struct TransportControls: View {
    var scale: CGFloat = 1
    var showsModeButtons = false

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 0) {
                if showsModeButtons { modeButton(.shuffle) }
                Spacer(minLength: 0)
                TransportButton(
                    symbol: "backward.fill",
                    size: 28 * scale,
                    label: t("player.tooltips.previous")
                ) {
                    player.previous()
                }
                Spacer(minLength: 0)
                TransportButton(
                    symbol: player.isPlaying ? "pause.fill" : "play.fill",
                    size: 42 * scale,
                    label: t(player.isPlaying ? "player.tooltips.pause" : "player.tooltips.play")
                ) {
                    player.togglePlayPause()
                }
                .overlay(alignment: .topTrailing) {
                    WithPerceptionTracking {
                        PlayerBufferingIndicator()
                            .offset(x: 6, y: -4)
                    }
                }
                Spacer(minLength: 0)
                TransportButton(
                    symbol: "forward.fill",
                    size: 28 * scale,
                    label: t("player.tooltips.next")
                ) {
                    player.next()
                }
                Spacer(minLength: 0)
                if showsModeButtons { modeButton(.repeat) }
            }
            .disabled(!player.hasMedia)
            .opacity(player.hasMedia ? 1 : 0.4)
        }
    }

    private func modeButton(_ mode: PlaybackModeButton.Mode) -> some View {
        PlaybackModeButton(mode: mode)
            .buttonStyle(TransportButtonStyle())
            .opacity(player.isRadio ? 0.35 : 1)
    }
}

/// Shuffle or Repeat: secondary while off, the primary color with a dot
/// beneath while on, as in the web player.
struct PlaybackModeButton: View {
    enum Mode { case shuffle, `repeat` }

    let mode: Mode
    var width: CGFloat = 44
    var symbolSize: CGFloat = 15
    var dotSize: CGFloat = 4
    var dotOffsetY: CGFloat = -6

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t
    @Environment(\.themeContext) private var theme
    @State private var feedback = 0

    var body: some View {
        WithPerceptionTracking {
            Button {
                feedback += 1
                switch mode {
                case .shuffle: player.toggleShuffle()
                case .repeat: player.cycleRepeat()
                }
            } label: {
                Image(systemName: symbol)
                    .font(.system(size: symbolSize, weight: .semibold))
                    .foregroundStyle(isOn ? AnyShapeStyle(theme.palette.primary) : AnyShapeStyle(.secondary))
                    .appSymbolTransition()
                    .frame(width: width, height: 44)
                    .overlay(alignment: .bottom) {
                        Circle()
                            .fill(theme.palette.primary)
                            .frame(width: dotSize, height: dotSize)
                            .offset(y: dotOffsetY)
                            .opacity(isOn ? 1 : 0)
                    }
                    .contentShape([.interaction, .hoverEffect], Circle())
            }
            .hoverEffect(.highlight)
            .disabled(player.isRadio)
            .animation(.smooth(duration: 0.2), value: isOn)
            .haptic(.selection, trigger: feedback)
            .accessibilityLabel(t(mode == .shuffle ? "shortcuts.playback.shuffle" : "shortcuts.playback.repeat"))
            .accessibilityHint(t(hintKey))
            .accessibilityAddTraits(isOn ? .isSelected : [])
            .help(t(hintKey))
        }
    }

    private var isOn: Bool {
        switch mode {
        case .shuffle: player.isShuffleActive
        case .repeat: player.repeatMode != .off
        }
    }

    private var symbol: String {
        switch mode {
        case .shuffle: "shuffle"
        case .repeat: player.repeatMode == .one ? "repeat.1" : "repeat"
        }
    }

    private var hintKey: String {
        switch mode {
        case .shuffle:
            player.isShuffleActive ? "player.tooltips.shuffle.disable" : "player.tooltips.shuffle.enable"
        case .repeat:
            switch player.repeatMode {
            case .off: "player.tooltips.repeat.enable"
            case .all: "player.tooltips.repeat.enableOne"
            case .one: "player.tooltips.repeat.disable"
            }
        }
    }
}

private struct TransportButton: View {
    let symbol: String
    let size: CGFloat
    let label: String
    let action: () -> Void

    var body: some View {
        WithPerceptionTracking {
            Button {
                action()
            } label: {
                Image(systemName: symbol)
                    .font(.system(size: size))
                    .contentTransition(.identity)
                    .frame(width: max(size * 1.9, 44), height: max(size * 1.9, 44))
                    .contentShape([.interaction, .hoverEffect], Circle())
            }
            .buttonStyle(TransportButtonStyle())
            .hoverEffect(.highlight)
            .accessibilityLabel(label)
            .help(label)
        }
    }
}

private struct TransportButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        WithPerceptionTracking {
            configuration.label
                .foregroundStyle(.white)
                .background {
                    WithPerceptionTracking {
                        Circle()
                            .fill(.white.opacity(configuration.isPressed ? 0.16 : 0))
                    }
                }
                .scaleEffect(configuration.isPressed ? 0.86 : 1)
                .animation(.spring(duration: 0.25), value: configuration.isPressed)
        }
    }
}
