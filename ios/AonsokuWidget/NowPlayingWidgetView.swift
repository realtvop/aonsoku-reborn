import AppIntents
import SwiftUI
import WidgetKit

private enum WidgetStyle {
    static let background = Color(red: 0.11, green: 0.11, blue: 0.118)
    static let accent = Color(red: 0.93, green: 0.576, blue: 0.694)
    static let secondary = Color.white.opacity(0.6)
    static let buttonFill = Color.white.opacity(0.16)
}

struct NowPlayingWidgetView: View {
    let entry: NowPlayingEntry
    /// iOS 17+: shows the play/pause button. iOS 16 shows the
    /// "Recently Played" or "Now Playing" label instead.
    let isInteractive: Bool

    @Environment(\.widgetFamily) private var family

    private var snapshot: NowPlayingWidgetSnapshot { entry.snapshot }
    private var strings: NowPlayingWidgetStrings { snapshot.strings }

    var body: some View {
        content
            .widgetBackground(
                family == .accessoryRectangular ? nil : WidgetStyle.background
            )
    }

    @ViewBuilder
    private var content: some View {
        if !snapshot.hasSong {
            EmptyNowPlaying(strings: strings, family: family)
        } else {
            switch family {
            case .systemMedium:
                medium
            case .accessoryRectangular:
                rectangular
            default:
                small
            }
        }
    }

    private var stateLabel: String {
        snapshot.isPlaying ? strings.nowPlaying : strings.recentlyPlayed
    }

    private var title: String { snapshot.title ?? "" }
    private var artist: String { snapshot.artist ?? "" }

    private var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                WidgetArtwork(image: entry.artwork, cornerRadius: 10)
                    .frame(width: 52, height: 52)
                Spacer(minLength: 4)
                AppMark()
            }
            Spacer(minLength: 4)
            if !isInteractive {
                Text(stateLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WidgetStyle.accent)
                    .lineLimit(1)
            }
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(artist)
                .font(.caption)
                .foregroundStyle(WidgetStyle.secondary)
                .lineLimit(1)
            if isInteractive {
                playButton(compact: true)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var medium: some View {
        HStack(spacing: 14) {
            WidgetArtwork(image: entry.artwork, cornerRadius: 12)
                .aspectRatio(1, contentMode: .fit)
            VStack(alignment: .leading, spacing: 2) {
                Text(stateLabel)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(WidgetStyle.accent)
                    .lineLimit(1)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(WidgetStyle.secondary)
                    .lineLimit(1)
                if isInteractive {
                    playButton(compact: false)
                        .padding(.top, 12)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .topTrailing) { AppMark() }
    }

    private var rectangular: some View {
        HStack(spacing: 8) {
            WidgetArtwork(image: entry.artwork, cornerRadius: 6)
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                Text(artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isInteractive, #available(iOS 17.0, *) {
                Button(intent: ToggleNowPlayingIntent()) {
                    Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 32, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(snapshot.isPlaying ? strings.pause : strings.play)
            }
        }
    }

    private var subtitle: String {
        guard let album = snapshot.album, !album.isEmpty else { return artist }
        return artist.isEmpty ? album : "\(artist) · \(album)"
    }

    @ViewBuilder
    private func playButton(compact: Bool) -> some View {
        if #available(iOS 17.0, *) {
            Button(intent: ToggleNowPlayingIntent()) {
                HStack(spacing: 6) {
                    Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                    Text(snapshot.isPlaying ? strings.pause : strings.play)
                        .lineLimit(1)
                }
                .font((compact ? Font.footnote : Font.subheadline).weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, compact ? 12 : 16)
                .padding(.vertical, compact ? 6 : 8)
                .background(Capsule().fill(WidgetStyle.buttonFill))
            }
            .buttonStyle(.plain)
        }
    }
}

private struct EmptyNowPlaying: View {
    let strings: NowPlayingWidgetStrings
    let family: WidgetFamily

    var body: some View {
        if family == .accessoryRectangular {
            HStack(spacing: 8) {
                Image(systemName: "music.note")
                    .font(.title3)
                Text(strings.emptyMessage)
                    .font(.caption)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                AppMark()
                Spacer(minLength: 0)
                Text(strings.emptyTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(strings.emptyMessage)
                    .font(.caption)
                    .foregroundStyle(WidgetStyle.secondary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

private struct AppMark: View {
    var body: some View {
        Image(systemName: "music.note")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(WidgetStyle.accent)
    }
}

private struct WidgetArtwork: View {
    let image: UIImage?
    let cornerRadius: CGFloat

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                WidgetStyle.accent.opacity(0.35)
                Image(systemName: "music.note")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

private extension View {
    /// iOS 17 asks widgets for a container background; iOS 16 paints it
    /// behind padded content. nil keeps the Lock Screen's own background.
    @ViewBuilder
    func widgetBackground(_ color: Color?) -> some View {
        if #available(iOS 17.0, *) {
            containerBackground(for: .widget) { color ?? .clear }
        } else if let color {
            padding().background(color)
        } else {
            self
        }
    }
}
