import AonsokuKit
import Perception
import SwiftUI

nonisolated struct MiniPlayerLayout {
    let compactProgress: CGFloat

    static let artworkCornerRadius: CGFloat = 4.5

    var artworkSide: CGFloat { 30 - 6 * compactProgress }
    var leadingPadding: CGFloat { 20 - 6 * compactProgress }

    func artworkFrame(in accessory: CGRect) -> CGRect {
        CGRect(
            x: accessory.minX + leadingPadding, y: accessory.midY - artworkSide / 2,
            width: artworkSide, height: artworkSide
        )
    }
}

/// The player in the tab bar accessory, as in Apple Music: the cover, the
/// song, Play/Pause and Next. A tap opens Now Playing. Beside the minimized
/// tab bar it keeps the cover, title, artist and Play/Pause. Swipe the pill
/// horizontally to move through the queue; hold it for the current song's menu.
struct MiniPlayer: View {
    var compactProgress: CGFloat = 0

    @ScaledMetric(relativeTo: .footnote) private var expandedTitleSize: CGFloat = 13
    @ScaledMetric(relativeTo: .caption) private var compactTitleSize: CGFloat = 12
    @ScaledMetric(relativeTo: .caption) private var expandedSubtitleSize: CGFloat = 12
    @ScaledMetric(relativeTo: .caption2) private var compactSubtitleSize: CGFloat = 11
    @ScaledMetric(relativeTo: .title3) private var expandedControlSize: CGFloat = 24
    @ScaledMetric(relativeTo: .body) private var compactControlSize: CGFloat = 21

    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    private var trackSwipe = PlayerTrackSwipe()

    var body: some View {
        WithPerceptionTracking {
            let layout = MiniPlayerLayout(compactProgress: compactProgress)
            let pill = HStack(spacing: mix(10, 7)) {
                Color.clear
                    .frame(width: layout.artworkSide, height: layout.artworkSide)
                trackSwipe.titles(height: mix(32, 28), leadingOverflow: 16, metadata: metadata)
                Spacer(minLength: 4)
                controls
            }
            .padding(.leading, layout.leadingPadding)
            .padding(.trailing, mix(7, 3))
            .foregroundStyle(.primary)
            .contentShape(.rect)
            .onTapGesture {
                open()
            }

            trackSwipe.attach(to: pill)
                .contextMenu {
                    if let song = player.currentSong {
                        SongMenuItems(song: song)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityAction(named: t("fullscreen.switchButton")) {
                    open()
                }
        }
    }

    private func open() {
        guard player.hasMedia else { return }
        router.presentNowPlaying()
    }

    @ViewBuilder
    private func metadata(_ metadata: PlayerTrackMetadata, isActive: Bool) -> some View {
        VStack(alignment: .leading, spacing: mix(1, 0)) {
            MarqueeText(text: metadata.title, respectsReduceMotion: false, isActive: isActive)
                .font(.system(size: mix(expandedTitleSize, compactTitleSize), weight: .semibold))
            if let subtitle = metadata.subtitle {
                subtitleView(subtitle, isActive: isActive)
                    .font(.system(size: mix(expandedSubtitleSize, compactSubtitleSize)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func subtitleView(_ subtitle: PlayerTrackMetadata.Subtitle, isActive: Bool) -> some View {
        switch subtitle {
        case let .device(name):
            HStack(spacing: 4) {
                Image(systemName: "hifispeaker.fill")
                MarqueeText(text: name, respectsReduceMotion: false, isActive: isActive)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
        case let .text(text):
            MarqueeText(text: text, respectsReduceMotion: false, isActive: isActive)
        }
    }

    private func mix(_ expanded: CGFloat, _ compact: CGFloat) -> CGFloat {
        expanded + (compact - expanded) * compactProgress
    }

    private var controls: some View {
        HStack(spacing: mix(10, 0)) {
            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: mix(expandedControlSize, compactControlSize)))
                    .appSymbolTransition()
                    .frame(width: 44, height: 44)
                    .contentShape([.interaction, .hoverEffect], Circle())
            }
            .hoverEffect(.highlight)
            .overlay(alignment: .topTrailing) {
                WithPerceptionTracking {
                    PlayerBufferingIndicator()
                        .offset(x: 2, y: -2)
                }
            }
            .accessibilityLabel(t(player.isPlaying ? "player.tooltips.pause" : "player.tooltips.play"))
            Button {
                player.next()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: expandedControlSize))
                    .frame(width: 44, height: 44)
                    .contentShape([.interaction, .hoverEffect], Circle())
            }
            .hoverEffect(.highlight)
            .frame(width: mix(44, 0))
            .opacity(1 - compactProgress)
            .clipped()
            .allowsHitTesting(compactProgress == 0)
            .accessibilityHidden(compactProgress > 0)
            .accessibilityLabel(t("player.tooltips.next"))
        }
        .buttonStyle(.touchFeedback)
    }
}

// MARK: - Shared pieces

/// The cover of what is playing: the song's, a radio badge, or a note
/// while nothing plays.
struct PlayerArtwork: View {
    var cornerRadius: CGFloat = 8
    var size: ArtworkSize = .medium

    @Environment(PlayerStore.self) private var player

    var body: some View {
        WithPerceptionTracking {
            if let song = player.currentSong {
                SongArtwork(song: song, size: size, cornerRadius: cornerRadius)
            } else if player.isRadio {
                RadioBadge(name: player.radio?.current?.name ?? "")
                    .overlay {
                        WithPerceptionTracking {
                            GeometryReader { proxy in
                                WithPerceptionTracking {
                                    Image(systemName: "dot.radiowaves.left.and.right")
                                        .font(.system(size: proxy.size.width * 0.32, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                }
                            }
                        }
                    }
                    .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
                    .aspectRatio(1, contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(AppStyle.tertiaryFill)
                    .overlay {
                        WithPerceptionTracking {
                            Image(systemName: "music.note")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .aspectRatio(1, contentMode: .fit)
            }
        }
    }
}

/// Titles for what is playing, shared by the mini player and Now Playing.
enum NowPlayingText {
    static func title(_ player: PlayerStore, _ t: Localizer) -> String {
        if let song = player.currentSong {
            return song.title
        }
        if player.isRadio, let station = player.radio?.current {
            return station.name
        }
        return t("player.noSongPlaying")
    }

    /// The artist, or Radio for a station.
    static func subtitle(_ player: PlayerStore, _ t: Localizer) -> String? {
        if let song = player.currentSong {
            return song.artistLine
        }
        if player.isRadio {
            return t("radios.label")
        }
        return nil
    }
}

#Preview("MiniPlayer") {
    MiniPlayerPreviewContainer()
}

private struct MiniPlayerPreviewContainer: View {
    @State private var app = AppModel(services: AppServices.shared)
    @State private var router = Router()

    var body: some View {
        WithPerceptionTracking {
            let layout = MiniPlayerLayout(compactProgress: 0)
            ZStack(alignment: .bottom) {
                Color.black.ignoresSafeArea()

                HStack {
                    MiniPlayer(compactProgress: 0)
                }
                .frame(height: 36)
                .padding(.vertical, 6)
                .appInteractiveGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(alignment: .leading) {
                    PlayerArtwork(cornerRadius: MiniPlayerLayout.artworkCornerRadius, size: .large)
                        .frame(width: layout.artworkSide, height: layout.artworkSide)
                        .padding(.leading, layout.leadingPadding)
                        .allowsHitTesting(false)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
            .appEnvironment(app, router: router)
        }
    }
}
