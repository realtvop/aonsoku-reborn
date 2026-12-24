import AonsokuKit
import Perception
import SwiftUI

// MARK: - Header

/// The top of an album, playlist or artist page, like the web's image
/// header: the cover over a band of its average color, then the kind of
/// page, the name, a subtitle and the details. Centered on a phone; the
/// cover beside the text on iPad. In a scroll view the header draws its own
/// band; a list draws it with `detailBand` instead.
struct DetailHeader<Cover: View, Subtitle: View, Actions: View>: View {
    /// "Album", "Playlist" or "Artist".
    let kind: String
    let title: String
    var metadata: [MetadataItem] = []
    let palette: ArtworkPalette?
    var drawsBand = true
    @ViewBuilder let cover: Cover
    @ViewBuilder let subtitle: Subtitle
    @ViewBuilder let actions: Actions

    @Environment(\.themeContext) private var theme
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            let isDark = theme.palette.isDark
            Group {
                #if os(macOS)
                MacArtworkDetailHeader {
                    cover
                } details: {
                    texts(alignment: .leading, isDark: isDark)
                } actions: {
                    actions
                }
                #else
                if sizeClass == .regular {
                    HStack(alignment: .bottom, spacing: 28) {
                        framedCover(side: 220)
                        VStack(alignment: .leading, spacing: 20) {
                            texts(alignment: .leading, isDark: isDark)
                            actions
                        }
                        .frame(maxWidth: .infinity, minHeight: 220, alignment: .bottomLeading)
                    }
                    .padding(.top, 16)
                } else {
                    VStack(spacing: 16) {
                        framedCover(side: 200)
                        texts(alignment: .center, isDark: isDark)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                }
                #endif
            }
            #if !os(macOS)
            .pageMargins()
            .padding(.bottom, sizeClass == .regular ? 16 : 8)
            #endif
            .foregroundStyle(isDark ? Color.white : Color.black)
            .environment(\.colorScheme, isDark ? .dark : .light)
            .background {
                WithPerceptionTracking {
                    if drawsBand {
                        // The effect clips the band to its bounds, so it comes
                        // before the band reaches past the header.
                        DetailBand(palette: palette)
                            .appBackgroundExtensionEffect()
                            .padding(.top, -DetailBand.overscroll)
                            .padding(.bottom, -DetailBand.fadeHeight)
                    }
                }
            }
        }
    }

    private func framedCover(side: CGFloat) -> some View {
        cover
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(0.45), radius: 10, y: 3)
    }

    private func texts(alignment: HorizontalAlignment, isDark: Bool) -> some View {
        let textAlignment: TextAlignment = alignment == .center ? .center : .leading
        return VStack(alignment: alignment, spacing: 4) {
            Text(kind)
                .font(.caption.weight(.medium))
                .opacity(0.8)
            Text(title)
                .displayFont(.title)
                .lineLimit(3)
                .multilineTextAlignment(textAlignment)
                .shadow(color: .black.opacity(isDark ? 0.25 : 0), radius: 6, y: 1)
                .accessibilityAddTraits(.isHeader)
            subtitle
                .multilineTextAlignment(textAlignment)
            if !metadata.isEmpty {
                MetadataLine(items: metadata, alignment: alignment)
                    .font(.subheadline)
                    .opacity(0.8)
                    .padding(.top, 2)
            }
        }
    }
}

#if os(macOS)
/// Reserves the cover's shadow inside the header's scroll content.
struct MacArtworkDetailHeader<Cover: View, Details: View, Actions: View>: View {
    @ViewBuilder let cover: Cover
    @ViewBuilder let details: Details
    @ViewBuilder let actions: Actions

    @Environment(\.appListHorizontalInset) private var listInset

    var body: some View {
        let artworkInset: CGFloat = 40
        // An inset list already starts its first row lower.
        let topInset = listInset > 0 ? artworkInset - AppMetrics.macInsetListTopMargin : artworkInset
        HStack(alignment: .center, spacing: 28) {
            cover
                .frame(width: 184, height: 184)
                .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
            VStack(alignment: .leading, spacing: 20) {
                details
                actions
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, artworkInset - listInset)
        .padding(.top, topInset)
        .padding(.bottom, artworkInset)
    }
}
#endif

/// The top of an album page, the library's or a source's: the cover, the
/// name, the artist and a line of details, with the play buttons beside the
/// cover on an iPad and a Mac. A phone's page puts them under the header.
struct AlbumHeader<Cover: View, Artist: View, Details: View, Actions: View>: View {
    let title: String
    @ViewBuilder let cover: Cover
    @ViewBuilder let artist: Artist
    @ViewBuilder let details: Details
    @ViewBuilder let actions: Actions

    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            #if os(macOS)
            MacArtworkDetailHeader {
                cover
            } details: {
                VStack(alignment: .leading, spacing: 4) {
                    titles(font: .title.bold())
                }
            } actions: {
                actions
            }
            #else
            if sizeClass == .regular {
                HStack(alignment: .bottom, spacing: 28) {
                    cover
                        .frame(width: 220, height: 220)
                    VStack(alignment: .leading, spacing: 20) {
                        VStack(alignment: .leading, spacing: 4) {
                            titles(font: .title.bold())
                        }
                        actions
                    }
                    .frame(maxWidth: .infinity, minHeight: 220, alignment: .bottomLeading)
                }
                .pageMargins()
                .padding(.top, 12)
            } else {
                VStack(spacing: 0) {
                    cover
                        .frame(width: 200, height: 200)
                        .padding(.horizontal, 24)
                    VStack(spacing: 4) {
                        titles(font: .title2.bold())
                    }
                    .multilineTextAlignment(.center)
                    .padding(.top, 18)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 20)
                .padding(.top, 8)
            }
            #endif
        }
    }

    @ViewBuilder
    private func titles(font: Font) -> some View {
        Text(title)
            .font(font)
            .foregroundStyle(Color.primary)
            .lineLimit(3)
            .accessibilityAddTraits(.isHeader)
        artist
            .font(.title3)
            .lineLimit(2)
        details
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.primary.opacity(0.8))
            .lineLimit(1)
            .padding(.top, 2)
    }
}

extension DetailHeader where Actions == EmptyView {
    init(
        kind: String,
        title: String,
        metadata: [MetadataItem] = [],
        palette: ArtworkPalette?,
        drawsBand: Bool = true,
        @ViewBuilder cover: () -> Cover,
        @ViewBuilder subtitle: () -> Subtitle
    ) {
        self.init(
            kind: kind,
            title: title,
            metadata: metadata,
            palette: palette,
            drawsBand: drawsBand,
            cover: cover,
            subtitle: subtitle
        ) {
            EmptyView()
        }
    }
}

/// The band behind a detail header: the cover's average color, held to a
/// muted range, washed with the theme's background the way the web header
/// overlays it, reaching up under the navigation bar, so pulling the page
/// down shows more of it, and fading into the page below the header.
struct DetailBand: View {
    let palette: ArtworkPalette?

    @Environment(\.themeContext) private var theme

    /// How far the band reaches above the header, enough for the bars and
    /// a long pull.
    static let overscroll: CGFloat = 1200
    /// The fade from the band into the page.
    static let fadeHeight: CGFloat = 96
    /// The most saturation the cover keeps on the band, in percent.
    private static let maxSaturation = 40.0
    /// The lightest the band gets in dark mode, in percent, so white header
    /// text stays clear on it.
    private static let darkModeLightness = 30.0
    /// The darkest the band gets in light mode, in percent, so black header
    /// text stays clear on it.
    private static let lightModeLightness = 60.0

    var body: some View {
        WithPerceptionTracking {
            let background = theme.palette.background
            let color = palette?.average.map { Self.bandColor($0, isDark: theme.palette.isDark) }
                ?? theme.palette.page
            VStack(spacing: 0) {
                ZStack {
                    color
                    background.opacity(0.2)
                }
                .frame(height: Self.overscroll)
                ZStack {
                    color
                    LinearGradient(
                        colors: [background.opacity(0.2), background.opacity(0.35), background.opacity(0.5)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                ZStack {
                    color
                    LinearGradient(
                        colors: [background.opacity(0.5), theme.palette.page],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .frame(height: Self.fadeHeight)
            }
            .accessibilityHidden(true)
        }
    }

    /// The cover's average color held to a muted saturation and to the
    /// lightness that keeps the header's text clear: dark enough for white
    /// text in dark mode, light enough for black text in light mode.
    static func bandColor(_ average: RGBColor, isDark: Bool) -> Color {
        var color = HSL(average)
        color.saturation = min(color.saturation, maxSaturation)
        color.lightness = isDark
            ? min(color.lightness, darkModeLightness)
            : max(color.lightness, lightModeLightness)
        return color.color
    }
}

extension View {
    /// Draws a `DetailHeader`'s band behind a list whose first row is the
    /// header, moving with the list's scroll. Apply before
    /// `themedBackground`, which paints the page behind it.
    func detailBand(_ palette: ArtworkPalette?, headerHeight: CGFloat) -> some View {
        modifier(ListDetailBand(palette: palette, headerHeight: headerHeight))
    }
}

private struct ListDetailBand: ViewModifier {
    let palette: ArtworkPalette?
    let headerHeight: CGFloat

    private struct Scroll: Equatable {
        var offset: CGFloat = 0
        var inset: CGFloat = 0
    }

    @State private var scroll = Scroll()

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content
                .appOnScrollGeometryChange(for: Scroll.self) { geometry in
                    // Past the band, the value stops changing, so scrolling the
                    // rest of the list does not redraw it.
                    let limit = headerHeight + DetailBand.fadeHeight + 1
                    return Scroll(
                        offset: min(geometry.contentOffset.y + geometry.contentInsets.top, limit),
                        inset: geometry.contentInsets.top
                    )
                } action: { _, value in
                    scroll = value
                }
                .background(alignment: .top) {
                    WithPerceptionTracking {
                        DetailBand(palette: palette)
                            .frame(height: DetailBand.overscroll + headerHeight + DetailBand.fadeHeight)
                            .offset(y: scroll.inset - scroll.offset - DetailBand.overscroll)
                            .ignoresSafeArea()
                    }
                }
        }
    }
}

// MARK: - Title

extension View {
    /// An inline navigation title that appears once the header showing the
    /// page's name has scrolled past `threshold`. Until then the bar and the
    /// status bar follow `headerIsDark`, for a header band that is lighter
    /// or darker than the page.
    func scrollRevealedTitle(_ title: String, threshold: CGFloat, headerIsDark: Bool? = nil) -> some View {
        modifier(ScrollRevealedTitle(title: title, threshold: threshold, headerIsDark: headerIsDark))
    }
}

private struct ScrollRevealedTitle: ViewModifier {
    let title: String
    let threshold: CGFloat
    let headerIsDark: Bool?

    @State private var isRevealed = false
    @Environment(PadNavigationChromeState.self) private var chrome: PadNavigationChromeState?

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content
                #if !os(macOS)
                // A Mac stack's toolbar title is `MacStackPage`'s, revealed
                // through `macInlinePageTitle` below.
                .navigationTitle(title)
                #endif
                .appTitleDisplayMode(.inline)
                .appShowNavigationBar()
                .appToolbarColorScheme(barColorScheme)
                .appOnScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentOffset.y + geometry.contentInsets.top > threshold
                } action: { _, revealed in
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isRevealed = revealed
                    }
                }
                #if os(macOS)
                .macInlinePageTitle(title, isVisible: isRevealed)
                #else
                .toolbar {
                    if chrome?.isPadRegular != true {
                        ToolbarItem(placement: .principal) {
                            WithPerceptionTracking {
                                Text(title)
                                    .displayFont(.inline)
                                    .lineLimit(1)
                                    .opacity(isRevealed ? 1 : 0)
                                    .accessibilityHidden(!isRevealed)
                            }
                        }
                        .appHideSharedBackground()
                    }
                }
                #endif
                .padTransparentNavigationChrome(suppressesTitle: true)
        }
    }

    private var barColorScheme: ColorScheme? {
        guard !isRevealed, let headerIsDark else { return nil }
        return headerIsDark ? .dark : .light
    }
}

// MARK: - Actions

/// The heart in a toolbar, filled and red while the item is a favorite.
struct FavoriteToolbarButton: View {
    let kind: FavoriteKind
    let id: String

    @Environment(FavoritesStore.self) private var favorites
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let isFavorite = favorites.isFavorite(kind, id: id)
            Button {
                Task { await favorites.toggle(kind, id: id) }
            } label: {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .foregroundStyle(isFavorite ? AnyShapeStyle(Color.red) : AnyShapeStyle(.tint))
                    .appSymbolTransition()
                    .appSymbolBounce(value: isFavorite)
            }
            .accessibilityLabel(t(isFavorite ? "options.unlike" : "options.like"))
            .haptic(.lightImpact, trigger: isFavorite)
        }
    }
}

/// The heart beside Play: red and filled while the item is a favorite, as
/// on the web.
struct FavoriteActionButton: View {
    let kind: FavoriteKind
    let id: String

    @Environment(FavoritesStore.self) private var favorites
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let isFavorite = favorites.isFavorite(kind, id: id)
            ActionIconButton(
                systemImage: isFavorite ? "heart.fill" : "heart",
                label: t(isFavorite ? "options.unlike" : "options.like"),
                foreground: isFavorite ? AnyShapeStyle(Color.red) : AnyShapeStyle(.tint)
            ) {
                Task { await favorites.toggle(kind, id: id) }
            }
            .appSymbolBounce(value: isFavorite)
            .haptic(.lightImpact, trigger: isFavorite)
        }
    }
}

/// Downloads a playlist for offline playback beside Play: an arrow, its
/// progress, then a check whose menu removes the download.
struct PlaylistDownloadButton: View {
    let playlistId: String

    @Environment(DownloadsStore.self) private var downloads
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let _ = downloads.revision
            switch downloads.state(ofPlaylist: playlistId) {
            case .notCached:
                ActionIconButton(systemImage: "arrow.down.circle", label: t("options.downloadPlaylist")) {
                    Task { await downloads.download(playlistId: playlistId) }
                }
            case let .downloading(completed, total):
                ProgressRing(progress: total > 0 ? Double(completed) / Double(total) : nil, diameter: 22)
                    .frame(width: 48, height: 48)
                    .accessibilityElement()
                    .accessibilityLabel(t("offline.badge.downloading"))
            case .cached:
                Menu {
                    Button(t("options.removeDownload"), systemImage: "trash", role: .destructive) {
                        Task { await downloads.remove(playlistId: playlistId) }
                    }
                } label: {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(.tint)
                        .frame(width: 48, height: 48)
                }
                .buttonStyle(.plain)
                .contentShape([.interaction, .hoverEffect], Circle())
                .hoverEffect(.highlight)
                .accessibilityLabel(t("offline.badge.downloaded"))
                .help(t("offline.badge.downloaded"))
            }
        }
    }
}

// MARK: - About

/// A link under the full notes or biography.
struct AboutLink: Identifiable, Hashable {
    let title: String
    let url: URL

    var id: URL { url }
}

/// A few lines of an album's notes or an artist's biography that open the
/// whole text in a sheet.
struct AboutCard: View {
    let title: String
    let text: AttributedString
    var links: [AboutLink] = []

    @State private var isPresented = false

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Button {
                isPresented = true
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    TitleDisclosureLabel {
                        Text(title)
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                    }
                    .displayFont(.inline)
                    Text(text.plainText)
                        .font(.subheadline)
                        .themeForeground(.mutedForeground)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .cardSurface()
            }
            .buttonStyle(.pressable)
            .accessibilityHint(t("generic.seeMore"))
            .sheet(isPresented: $isPresented) {
                WithPerceptionTracking {
                    AboutSheet(title: title, text: text, links: links)
                }
            }
        }
    }
}

private struct AboutSheet: View {
    let title: String
    let text: AttributedString
    let links: [AboutLink]

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WithPerceptionTracking {
            AppSheetStack {
                WithPerceptionTracking {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            Text(text)
                                .font(.body)
                                .lineSpacing(3)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if !links.isEmpty {
                                VStack(spacing: 10) {
                                    ForEach(links) { link in
                                        WithPerceptionTracking {
                                            Link(destination: link.url) {
                                                Label(link.title, systemImage: "arrow.up.forward.app")
                                                    .frame(maxWidth: .infinity)
                                            }
                                            .appGlassButtonStyle()
                                            .controlSize(.large)
                                        }
                                    }
                                }
                            }
                        }
                        .padding(20)
                    }
                    .appSheetBar(title, close: .trailing) {
                        dismiss()
                    }
                }
            }
            .appResizableSheet()
        }
    }
}
