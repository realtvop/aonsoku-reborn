import AonsokuKit
import Perception
import SwiftUI

// Player pieces with no UIKit in them, shared by the iOS mini player and Now
// Playing and by the Mac player bar and inspector.

// MARK: - Artwork and titles

/// The cover of what is playing: the song's, a radio badge, or a note
/// while nothing plays.
struct PlayerArtwork: View {
    /// Nil follows `Layout.artworkRadius(side:)`.
    var cornerRadius: CGFloat?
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
                    .clipShape(ArtworkShape(cornerRadius: cornerRadius))
                    .aspectRatio(1, contentMode: .fit)
            } else {
                ArtworkShape(cornerRadius: cornerRadius)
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

    /// The song's artist, or Radio for a station.
    static func subtitle(_ player: PlayerStore, _ t: Localizer) -> String? {
        if let song = player.currentSong {
            return subtitle(of: song)
        }
        if player.isRadio {
            return t("radios.label")
        }
        return nil
    }

    /// The artist, then on a Mac the album, as Apple Music shows them.
    static func subtitle(of song: Song) -> String {
        #if os(macOS)
        if !song.album.isEmpty {
            return "\(song.artistLine) — \(song.album)"
        }
        #endif
        return song.artistLine
    }
}

// MARK: - Buffering

/// The full player's sign that this device waits for audio, as in the web
/// player: once it has waited for 800ms while meant to play, moving stripes
/// cover the part of the progress track still to play. Lay it over the
/// track at the track's size. Pause stays available, and the mini player
/// and the player bars show nothing.
struct BufferingTrackStripes: View {
    /// 0...1 of the track already played, which keeps its own color.
    let progress: Double
    /// False hides the stripes, as while the track is dragged.
    var isEnabled = true

    @Environment(PlayerStore.self) private var player
    @State private var hasWaited = false

    private var isBuffering: Bool {
        player.remoteNowPlaying == nil && player.isPlaying && player.isBuffering
    }

    var body: some View {
        WithPerceptionTracking {
            let isShown = hasWaited && isBuffering && isEnabled
            ZStack {
                Color.clear
                if isShown {
                    BufferingStripes()
                        .mask(alignment: .trailing) {
                            GeometryReader { proxy in
                                Rectangle()
                                    .frame(width: proxy.size.width * (1 - min(max(progress, 0), 1)))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                        }
                        .transition(.opacity)
                }
            }
            .clipShape(Capsule())
            .animation(.easeInOut(duration: 0.25), value: isShown)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: isBuffering) {
                hasWaited = false
                guard isBuffering else { return }
                do {
                    try await Task.sleep(for: .milliseconds(800))
                    try Task.checkCancellation()
                    hasWaited = true
                } catch {
                    // Pausing, finishing the load or changing targets cancels it.
                }
            }
        }
    }
}

/// The web player's buffering pattern: bands 6 points across at 45° that
/// move toward the end of the track, and stand still under Reduce Motion.
/// It is laid over the track's own color: the light bands brighten it and
/// the others dim it.
struct BufferingStripes: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// One light and one dark band, measured along the track.
    private static let period: CGFloat = 12 * CGFloat(2).squareRoot()
    /// The time one period takes to pass.
    private static let cycle: TimeInterval = 0.6

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            Canvas { context, size in
                let elapsed = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                let phase = CGFloat(elapsed.truncatingRemainder(dividingBy: Self.cycle) / Self.cycle) * Self.period
                let half = Self.period / 2
                var light = Path()
                var dark = Path()
                var x = phase - Self.period - size.height
                while x < size.width {
                    light.addPath(Self.band(at: x, width: half, height: size.height))
                    dark.addPath(Self.band(at: x + half, width: half, height: size.height))
                    x += Self.period
                }
                context.fill(dark, with: .color(.black.opacity(0.3)))
                context.fill(light, with: .color(.white.opacity(0.26)))
            }
        }
        .flipsForRightToLeftLayoutDirection(true)
    }

    /// A band leaning forward, like "/", starting at `x` along the bottom.
    private static func band(at x: CGFloat, width: CGFloat, height: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: x, y: height))
        path.addLine(to: CGPoint(x: x + width, y: height))
        path.addLine(to: CGPoint(x: x + width + height, y: 0))
        path.addLine(to: CGPoint(x: x + height, y: 0))
        path.closeSubpath()
        return path
    }
}

// MARK: - Background

/// One opaque fill for every player page and pinned header. Blending the
/// colors before drawing avoids translucent layers and conditional insertion
/// transitions exposing the dark theme underneath.
struct NowPlayingBackground: View {
    @Environment(\.nowPlayingPalette) private var palette
    @Environment(SettingsStore.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        WithPerceptionTracking {
            let appearance = settings.settings.appearance
            let base = appearance.darkTheme.palette.background
            let cover = (palette?.average ?? palette?.colors.first).map(Color.init) ?? base
            base.appMix(with: cover, by: min(max(appearance.nowPlayingColorIntensity, 0), 1))
                .animation(reduceMotion ? .linear(duration: 0.15) : .smooth(duration: 0.6), value: palette)
        }
    }
}

extension EnvironmentValues {
    @Entry var nowPlayingPalette: ArtworkPalette?
}
