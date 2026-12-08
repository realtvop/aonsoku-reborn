import AppIntents
import SwiftUI
import WidgetKit

private enum WidgetStyle {
    static let background = Color(red: 0.11, green: 0.11, blue: 0.118)
    /// Aonsoku's green, lifted a little to read on the dark background.
    static let accent = Color(red: 0.204, green: 0.78, blue: 0.435)
    static let secondary = Color.white.opacity(0.55)
    static let buttonFill = Color.white.opacity(0.12)
    static let artworkStroke = Color.white.opacity(0.08)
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
                WidgetArtwork(image: entry.artwork, cornerRadius: 7)
                    .frame(width: 50, height: 50)
                Spacer(minLength: 4)
                AonsokuMark(size: 18)
            }
            Spacer(minLength: 6)
            if !isInteractive {
                StateLabel(text: stateLabel)
                    .padding(.bottom, 2)
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(artist)
                .font(.system(size: 12))
                .foregroundStyle(WidgetStyle.secondary)
                .lineLimit(1)
                .padding(.top, 1)
            if isInteractive {
                playButton(compact: true)
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var medium: some View {
        HStack(spacing: 14) {
            WidgetArtwork(image: entry.artwork, cornerRadius: 9)
                .aspectRatio(1, contentMode: .fit)
            VStack(alignment: .leading, spacing: 0) {
                StateLabel(text: stateLabel)
                    .padding(.bottom, 3)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 14))
                    .foregroundStyle(WidgetStyle.secondary)
                    .lineLimit(1)
                    .padding(.top, 1)
                if isInteractive {
                    playButton(compact: false)
                        .padding(.top, 10)
                }
            }
            .padding(.trailing, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .overlay(alignment: .topTrailing) { AonsokuMark(size: 18) }
    }

    private var rectangular: some View {
        HStack(spacing: 8) {
            WidgetArtwork(image: entry.artwork, cornerRadius: 5)
                .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(artist)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isInteractive, #available(iOS 17.0, *) {
                Button(intent: ToggleNowPlayingIntent()) {
                    Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 28, height: 38)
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
                HStack(spacing: compact ? 4 : 5) {
                    Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: compact ? 9 : 10, weight: .bold))
                    Text(snapshot.isPlaying ? strings.pause : strings.play)
                        .font(.system(size: compact ? 12 : 13, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, compact ? 10 : 12)
                .padding(.vertical, compact ? 5 : 6)
                .background(Capsule().fill(WidgetStyle.buttonFill))
            }
            .buttonStyle(.plain)
        }
    }
}

private struct StateLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .textCase(.uppercase)
            .kerning(0.2)
            .foregroundStyle(WidgetStyle.accent)
            .lineLimit(1)
    }
}

private struct EmptyNowPlaying: View {
    let strings: NowPlayingWidgetStrings
    let family: WidgetFamily

    var body: some View {
        if family == .accessoryRectangular {
            HStack(spacing: 8) {
                Image("AonsokuLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                Text(strings.emptyMessage)
                    .font(.system(size: 12))
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                AonsokuMark(size: 22)
                Spacer(minLength: 0)
                Text(strings.emptyTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text(strings.emptyMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(WidgetStyle.secondary)
                    .lineLimit(2)
                    .padding(.top, 1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

/// The Aonsoku logo (concentric rings), drawn in the accent color.
private struct AonsokuMark: View {
    let size: CGFloat

    var body: some View {
        Image("AonsokuLogo")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(WidgetStyle.accent)
            .accessibilityHidden(true)
    }
}

private struct WidgetArtwork: View {
    let image: UIImage?
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.white.opacity(0.08)
                Image("AonsokuLogo")
                    .resizable()
                    .scaledToFit()
                    .padding(12)
                    .foregroundStyle(.white.opacity(0.35))
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(WidgetStyle.artworkStroke, lineWidth: 0.5))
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
