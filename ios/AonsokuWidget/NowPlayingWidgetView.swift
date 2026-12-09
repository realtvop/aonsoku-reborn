import AppIntents
import SwiftUI
import WidgetKit

private typealias Colors = WidgetMetrics.Colors

struct NowPlayingWidgetView: View {
    let entry: NowPlayingEntry
    /// iOS 17+: shows the play/pause button. iOS 16 shows the
    /// "Recently Played" or "Now Playing" label instead.
    let isInteractive: Bool

    @Environment(\.widgetFamily) private var family

    private var snapshot: NowPlayingWidgetSnapshot { entry.snapshot }
    private var strings: NowPlayingWidgetStrings { snapshot.strings }

    var body: some View {
        if family == .accessoryRectangular {
            content
                .widgetBackground(nil)
        } else {
            // The widget pads itself instead of using the system's content
            // margins, so the layout and the logo's corner inset match on
            // every iOS version.
            content
                .padding(WidgetMetrics.contentMargin)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topTrailing) {
                    AonsokuMark(size: logoSize)
                        .padding(.top, WidgetMetrics.logoInset)
                        .padding(.trailing, WidgetMetrics.logoInset)
                }
                .widgetBackground(background)
        }
    }

    private var logoSize: CGFloat {
        family == .systemMedium
            ? WidgetMetrics.Medium.logoSize
            : WidgetMetrics.Small.logoSize
    }

    /// The full-screen player's background for the song, which the app
    /// computes; the dark theme's background until it has.
    private var background: Color {
        guard snapshot.hasSong, let color = snapshot.background else {
            return Colors.background
        }
        return Color(.sRGB, red: color.red, green: color.green, blue: color.blue)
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
        typealias M = WidgetMetrics.Small
        // Everything sits together, centered vertically; the logo is in the
        // corner (see `body`).
        return VStack(alignment: .leading, spacing: 0) {
            WidgetArtwork(image: entry.artwork, cornerRadius: M.artworkCornerRadius)
                .frame(width: M.artworkSize, height: M.artworkSize)
                .padding(.bottom, M.artworkToText)
            if !isInteractive {
                StateLabel(text: stateLabel)
                    .padding(.bottom, M.labelToTitle)
            }
            Text(title)
                .font(.system(size: M.titleSize, weight: M.titleWeight))
                .foregroundStyle(Colors.title)
                .lineLimit(1)
            Text(artist)
                .font(.system(size: M.artistSize))
                .foregroundStyle(Colors.secondary)
                .lineLimit(1)
                .padding(.top, M.titleToArtist)
            if isInteractive {
                playButton(.compact)
                    .padding(.top, M.artistToButton)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var medium: some View {
        typealias M = WidgetMetrics.Medium
        return HStack(spacing: M.artworkToText) {
            WidgetArtwork(image: entry.artwork, cornerRadius: M.artworkCornerRadius)
                .aspectRatio(1, contentMode: .fit)
            // The title and subtitle stay centered vertically with or without
            // the button: the label's block above them and the button's
            // block below have the same height, because each holds both and
            // hides the other.
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    if isInteractive {
                        mediumButtonSlot.hidden()
                    }
                    mediumLabelSlot
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.system(size: M.titleSize, weight: M.titleWeight))
                        .foregroundStyle(Colors.title)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: M.subtitleSize))
                        .foregroundStyle(Colors.secondary)
                        .lineLimit(1)
                        .padding(.top, M.titleToSubtitle)
                }
                ZStack(alignment: .topLeading) {
                    mediumLabelSlot.hidden()
                    if isInteractive {
                        mediumButtonSlot
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, M.textTrailingInset)
        }
    }

    private var rectangular: some View {
        typealias M = WidgetMetrics.Rectangular
        return HStack(spacing: M.spacing) {
            WidgetArtwork(image: entry.artwork, cornerRadius: M.artworkCornerRadius)
                .frame(width: M.artworkSize, height: M.artworkSize)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.system(size: M.titleSize, weight: M.titleWeight))
                    .lineLimit(1)
                Text(artist)
                    .font(.system(size: M.artistSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isInteractive, #available(iOS 17.0, *) {
                Button(intent: ToggleNowPlayingIntent()) {
                    Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: M.iconSize, weight: M.iconWeight))
                        .frame(width: M.buttonWidth, height: M.artworkSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(snapshot.isPlaying ? strings.pause : strings.play)
            }
        }
    }

    private var mediumLabelSlot: some View {
        StateLabel(text: stateLabel)
            .padding(.bottom, WidgetMetrics.Medium.labelToTitle)
    }

    private var mediumButtonSlot: some View {
        playButton(.regular)
            .padding(.top, WidgetMetrics.Medium.subtitleToButton)
    }

    private var subtitle: String {
        guard let album = snapshot.album, !album.isEmpty else { return artist }
        return artist.isEmpty ? album : "\(artist) · \(album)"
    }

    @ViewBuilder
    private func playButton(_ metrics: WidgetMetrics.Button) -> some View {
        if #available(iOS 17.0, *) {
            Button(intent: ToggleNowPlayingIntent()) {
                HStack(spacing: metrics.iconToText) {
                    Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: metrics.iconSize, weight: metrics.iconWeight))
                    Text(snapshot.isPlaying ? strings.pause : strings.play)
                        .font(.system(size: metrics.textSize, weight: metrics.textWeight))
                        .lineLimit(1)
                }
                .foregroundStyle(Colors.buttonText)
                .padding(.horizontal, metrics.horizontalPadding)
                .padding(.vertical, metrics.verticalPadding)
                .background(Capsule().fill(Colors.buttonFill))
            }
            .buttonStyle(.plain)
        }
    }
}

private struct StateLabel: View {
    typealias M = WidgetMetrics.StateLabel
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: M.fontSize, weight: M.weight))
            .textCase(M.uppercase ? .uppercase : nil)
            .kerning(M.kerning)
            .foregroundStyle(Colors.accent)
            .lineLimit(1)
    }
}

private struct EmptyNowPlaying: View {
    typealias M = WidgetMetrics.Empty
    let strings: NowPlayingWidgetStrings
    let family: WidgetFamily

    var body: some View {
        if family == .accessoryRectangular {
            HStack(spacing: 8) {
                Image("AonsokuLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: M.rectangularLogoSize, height: M.rectangularLogoSize)
                Text(strings.emptyMessage)
                    .font(.system(size: M.messageSize))
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            // The logo is in the corner (see `NowPlayingWidgetView.body`).
            VStack(alignment: .leading, spacing: 0) {
                Spacer(minLength: 0)
                Text(strings.emptyTitle)
                    .font(.system(size: M.titleSize, weight: .semibold))
                    .foregroundStyle(Colors.title)
                Text(strings.emptyMessage)
                    .font(.system(size: M.messageSize))
                    .foregroundStyle(Colors.secondary)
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
            .foregroundStyle(Colors.accent)
            .accessibilityHidden(true)
    }
}

private struct WidgetArtwork: View {
    let image: UIImage?
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            Colors.artworkPlaceholder
            if let image {
                // A cover that is not square sits whole in the middle of
                // its box, as in the app and the web player.
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .clipShape(shape)
            } else {
                Image("AonsokuLogo")
                    .resizable()
                    .scaledToFit()
                    .padding(12)
                    .foregroundStyle(Colors.artworkPlaceholderLogo)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Colors.artworkStroke, lineWidth: 0.5))
    }
}

private extension View {
    /// iOS 17 asks widgets for a container background; iOS 16 paints it
    /// behind the content. nil keeps the Lock Screen's own background.
    @ViewBuilder
    func widgetBackground(_ color: Color?) -> some View {
        if #available(iOS 17.0, *) {
            containerBackground(for: .widget) { color ?? .clear }
        } else if let color {
            background(color)
        } else {
            self
        }
    }
}
