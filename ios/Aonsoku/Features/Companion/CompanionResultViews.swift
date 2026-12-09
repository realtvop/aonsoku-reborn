import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

// MARK: - Results

extension CompanionDiscoveryResult {
    var rowId: String { "\(provider):\(externalId)" }

    var symbol: String {
        switch type {
        case .track: "music.note"
        case .album: "square.stack"
        case .playlist: "music.note.list"
        case .artist: "music.mic"
        case .station: "dot.radiowaves.left.and.right"
        }
    }

    /// The result as a preview song, when it can play at once.
    var previewSong: Song? {
        guard supportsInstantPreview, let previewPath else { return nil }
        return CompanionPreviewSong.song(
            mediaPath: previewPath, title: title, artist: artist, album: album,
            duration: durationSec, artworkPath: artworkUrl
        )
    }

    /// The cover through the cover cache, which loads Companion artwork.
    var coverId: String? {
        CompanionPreviewSong.coverArtId(artworkPath: artworkUrl)
    }

    var year: String? {
        guard let releaseDate, releaseDate.count >= 4 else { return nil }
        return String(releaseDate.prefix(4))
    }

    var sourceLink: URL? {
        sourceUrl.flatMap(URL.init(string:))
    }
}

extension CompanionCapabilities {
    /// The page a result opens, when its provider has one for its kind.
    func route(for result: CompanionDiscoveryResult) -> AppRoute? {
        guard let kind = CompanionLookupKind(rawValue: result.type.rawValue) else { return nil }
        return route(provider: result.provider, kind: kind, externalId: result.externalId)
    }

    /// The artist page of a result, when there is one.
    func artistRoute(for result: CompanionDiscoveryResult) -> AppRoute? {
        guard let id = result.artistId else { return nil }
        return route(provider: result.provider, kind: .artist, externalId: id)
    }

    func canDownload(_ result: CompanionDiscoveryResult) -> Bool {
        result.type != .artist && modules.workflow.enabled &&
            (result.downloadWorkflowIds.map { !$0.isEmpty } ?? (result.sourceUrl != nil))
    }

    func providerName(_ id: String) -> String {
        providers.first { $0.id == id }?.rpcName ?? id
    }

    private func route(provider: String, kind: CompanionLookupKind, externalId: String) -> AppRoute? {
        guard providers.first(where: { $0.id == provider })?.lookup?.contains(kind.rawValue) == true else {
            return nil
        }
        return .companionItem(provider: provider, kind: kind, externalId: externalId)
    }
}

extension CompanionSection {
    var rowId: String { "\(provider):\(feed ?? ""):\(id)" }
}

extension CompanionSectionMore {
    var route: AppRoute {
        .companionFeed(provider: provider, feed: feed, cursor: cursor)
    }
}

/// A result at its place in a list, which can hold the same one twice.
struct CompanionEntry: Identifiable {
    let index: Int
    let result: CompanionDiscoveryResult

    var id: String { "\(index):\(result.rowId)" }
}

extension Array where Element == CompanionDiscoveryResult {
    var entries: [CompanionEntry] {
        enumerated().map { CompanionEntry(index: $0.offset, result: $0.element) }
    }
}

// MARK: - Actions

/// Opens the download sheet for a result, on the page that shows it.
struct CompanionDownloadAction: Equatable {
    /// The page's sheet, which stays the same across updates.
    let id: UUID
    let open: (CompanionDiscoveryResult) -> Void

    func callAsFunction(_ result: CompanionDiscoveryResult) {
        open(result)
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

extension EnvironmentValues {
    @Entry var companionDownload: CompanionDownloadAction?
}

extension View {
    /// Presents the download sheet the rows and tiles inside ask for.
    func companionDownloads() -> some View {
        modifier(CompanionDownloads())
    }
}

private struct CompanionDownloads: ViewModifier {
    @State private var request: CompanionTriggerRequest?
    @State private var id = UUID()

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            let request = $request
            content
                .environment(\.companionDownload, CompanionDownloadAction(id: id) {
                    request.wrappedValue = CompanionTriggerRequest(discoveryResult: $0)
                })
                .sheet(item: request) { request in
                    CompanionTriggerSheet(request: request)
                }
        }
    }
}

/// What a result does when it is tapped: it opens its page when its provider
/// has one, otherwise it plays its preview.
struct CompanionResultAction {
    let route: AppRoute?
    let song: Song?

    @MainActor
    init(_ result: CompanionDiscoveryResult, capabilities: CompanionCapabilities?) {
        route = capabilities?.route(for: result)
        song = result.previewSong
    }

    var isEnabled: Bool { route != nil || song != nil }

    @MainActor
    func perform(router: Router, player: PlayerStore, previews: CompanionPreviewList) {
        if let route {
            router.navigate(to: route)
        } else if let song {
            previews.play(song, with: player)
        }
    }
}

/// The secondary actions of a result, in its menu and context menu: its
/// preview, a download, its artist and where it comes from.
struct CompanionResultMenuItems: View {
    let result: CompanionDiscoveryResult
    let previews: CompanionPreviewList

    @Environment(CompanionStore.self) private var companion
    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @Environment(\.companionDownload) private var download

    var body: some View {
        WithPerceptionTracking {
            if let song = result.previewSong {
                let isPlaying = player.currentSong?.id == song.id && player.isPlaying
                Button {
                    previews.play(song, with: player)
                } label: {
                    Label(
                        t(isPlaying ? "player.tooltips.pause" : "companion.discover.preview"),
                        systemImage: isPlaying ? "pause.fill" : "play.fill"
                    )
                }
            }
            if let download, companion.capabilities?.canDownload(result) == true {
                Button {
                    download(result)
                } label: {
                    Label(t("companion.discover.download"), systemImage: "arrow.down.circle")
                }
            }
            if let route = companion.capabilities?.artistRoute(for: result) {
                Button {
                    router.navigate(to: route)
                } label: {
                    Label(t("options.goto.artist"), systemImage: "music.mic")
                }
            }
            if let link = result.sourceLink {
                Link(destination: link) {
                    Label(link.host() ?? link.absoluteString, systemImage: "safari")
                }
            }
        }
    }

    /// Whether the menu has anything in it.
    @MainActor
    static func hasItems(_ result: CompanionDiscoveryResult, capabilities: CompanionCapabilities?) -> Bool {
        result.previewSong != nil || result.sourceLink != nil
            || capabilities?.canDownload(result) == true || capabilities?.artistRoute(for: result) != nil
    }
}

// MARK: - Artwork

/// A result's cover, round for artists, which shows the equalizer while its
/// preview plays and a spinner while it buffers.
struct CompanionResultArtwork: View {
    let result: CompanionDiscoveryResult
    var size: ArtworkSize = .medium
    var indicatorSize: CGFloat = 24

    @Environment(PlayerStore.self) private var player

    var body: some View {
        WithPerceptionTracking {
            let isRound = result.type == .artist
            ArtworkImage(id: result.coverId, size: size, isCircular: isRound, placeholder: result.symbol)
                .overlay {
                    WithPerceptionTracking {
                        if let song = result.previewSong, player.currentSong?.id == song.id {
                            ZStack {
                                (isRound ? AnyShape(Circle()) : AnyShape(ArtworkShape()))
                                    .fill(.black.opacity(0.4))
                                CompanionPlaybackMark(size: indicatorSize)
                                    .foregroundStyle(.white)
                                    .environment(\.colorScheme, .dark)
                            }
                            .allowsHitTesting(false)
                        }
                    }
                }
        }
    }
}

/// The current preview's state: a spinner while it buffers, otherwise the
/// equalizer, still while paused.
struct CompanionPlaybackMark: View {
    var size: CGFloat = 16

    @Environment(PlayerStore.self) private var player

    var body: some View {
        WithPerceptionTracking {
            if player.isBuffering {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: size, height: size)
            } else {
                NowPlayingIndicator(isPlaying: player.isPlaying, size: size)
            }
        }
    }
}

/// A small check on a result that is already in the library.
struct CompanionInLibraryMark: View {
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Image(systemName: "checkmark.circle.fill")
                .imageScale(.small)
                .foregroundStyle(.green)
                .help(t("companion.discover.inLibrary"))
                .accessibilityLabel(t("companion.discover.inLibrary"))
        }
    }
}

// MARK: - Row

/// What a result row shows before the title.
enum CompanionRowLeading: Equatable {
    case artwork
    /// A track number, without the cover.
    case number(Int?)
    /// A chart position before the cover.
    case ranked(Int)
}

/// A result as a row: one action for the whole row (its page, or its
/// preview), and a menu at the end for the rest. In a list, a swipe
/// downloads it.
struct CompanionResultRow: View {
    let result: CompanionDiscoveryResult
    let previews: CompanionPreviewList
    var leading = CompanionRowLeading.artwork
    var showsProvider = false
    /// A row of a `List`, with its insets and swipe actions.
    var isListRow = false

    @Environment(CompanionStore.self) private var companion
    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @Environment(\.companionDownload) private var download
    @State private var isHovered = false

    var body: some View {
        WithPerceptionTracking {
            let capabilities = companion.capabilities
            let action = CompanionResultAction(result, capabilities: capabilities)
            let hasMenu = CompanionResultMenuItems.hasItems(result, capabilities: capabilities)
            ZStack(alignment: .trailing) {
                primary(action, hasMenu: hasMenu)
                if hasMenu {
                    menuButton
                }
            }
            .contextMenu {
                CompanionResultMenuItems(result: result, previews: previews)
            }
            .onHover { isHovered = $0 }
            .modifier(CompanionListRowStyle(isEnabled: isListRow, download: downloadAction))
        }
    }

    @ViewBuilder
    private func primary(_ action: CompanionResultAction, hasMenu: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let label = content
            .padding(.leading, 8)
            .padding(.trailing, hasMenu ? AppMetrics.iconButton + 4 : 8)
            .frame(minHeight: AppMetrics.rowHeight)
            #if os(macOS)
            .background {
                if isHovered && action.isEnabled {
                    shape.themeFill(.accent)
                }
            }
            #endif
            .contentShape(.interaction, shape)
            .contentShape(.hoverEffect, shape)
        Group {
            if action.isEnabled {
                Button {
                    action.perform(router: router, player: player, previews: previews)
                } label: {
                    label
                }
                .buttonStyle(.touchFeedback)
                .hoverEffect(.highlight)
            } else {
                label
            }
        }
        // The highlight reaches past the margins; the text stays on them.
        .padding(.leading, -8)
    }

    private var content: some View {
        HStack(spacing: 12) {
            leadingView
            VStack(alignment: .leading, spacing: 2) {
                Text(result.title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary))
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .themeForeground(.mutedForeground)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if result.inLibrary {
                CompanionInLibraryMark()
            }
            if let duration = result.durationSec, duration > 0 {
                Text(Formatters.clock(duration))
                    .font(.footnote)
                    .monospacedDigit()
                    .themeForeground(.mutedForeground)
            }
        }
    }

    @ViewBuilder
    private var leadingView: some View {
        switch leading {
        case .artwork:
            artwork
        case let .ranked(rank):
            HStack(spacing: 10) {
                Text(String(rank))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .themeForeground(.mutedForeground)
                    .frame(minWidth: 22, alignment: .trailing)
                artwork
            }
        case let .number(number):
            Group {
                if isCurrent {
                    CompanionPlaybackMark()
                        .foregroundStyle(.tint)
                } else {
                    Text(number.map(String.init) ?? "")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .themeForeground(.mutedForeground)
                }
            }
            .frame(minWidth: 26)
        }
    }

    private var artwork: some View {
        let side = AppMetrics.rowArtwork()
        return CompanionResultArtwork(result: result, size: .small, indicatorSize: 18)
            .frame(width: side, height: side)
    }

    private var menuButton: some View {
        let label = t("playlist.buttons.options", ["name": result.title])
        return Menu {
            CompanionResultMenuItems(result: result, previews: previews)
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.semibold))
                .themeForeground(.mutedForeground)
                .frame(width: 28, height: 28)
                #if os(macOS)
                .contentShape(Circle())
                #endif
        }
        .appButtonMenu()
        #if os(macOS)
        .buttonStyle(.plain)
        #else
        .buttonStyle(.borderless)
        #endif
        .menuIndicator(.hidden)
        .opacity(showsMenuButton ? 1 : 0)
        .contentShape([.interaction, .hoverEffect], Circle())
        .hoverEffect(.highlight)
        .frame(width: AppMetrics.iconButton, height: AppMetrics.iconButton)
        .accessibilityLabel(label)
        .help(label)
    }

    /// A Mac shows the menu button under the pointer only, as on song rows;
    /// a right click opens the same menu.
    private var showsMenuButton: Bool {
        #if os(macOS)
        isHovered
        #else
        true
        #endif
    }

    private var isCurrent: Bool {
        guard let song = result.previewSong else { return false }
        return player.currentSong?.id == song.id
    }

    private var downloadAction: (() -> Void)? {
        guard let download, companion.capabilities?.canDownload(result) == true else { return nil }
        let result = result
        return { download(result) }
    }

    private var subtitle: String? {
        var parts = [result.artist, result.album].compactMap { $0?.isEmpty == false ? $0 : nil }
        if showsProvider {
            parts.append(companion.capabilities?.providerName(result.provider) ?? result.provider)
        }
        if let quality = result.qualityHint, !quality.isEmpty {
            parts.append(quality)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The insets, background and swipe action of a result row in a `List`.
private struct CompanionListRowStyle: ViewModifier {
    let isEnabled: Bool
    let download: (() -> Void)?

    @Environment(Localizer.self) private var t

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            if isEnabled {
                content
                    .listRowSeparator(.hidden)
                    .compactRowInsets(vertical: 2, trailingInset: 8)
                    .themedRow(plain: true)
                    .appSwipeActions(edge: .trailing, allowsFullSwipe: true) {
                        if let download {
                            Button(action: download) {
                                Label(t("companion.discover.download"), systemImage: "arrow.down.circle")
                            }
                            .tint(.accentColor)
                        }
                    }
            } else {
                content
            }
        }
    }
}

// MARK: - Tile

/// A result as a tile, as Home's: its cover, title and artist, round and
/// centered for an artist. A tap opens its page or plays its preview; the
/// context menu has the rest, and on a Mac a play button over the cover
/// plays the preview of one that opens a page.
struct CompanionTile: View {
    let result: CompanionDiscoveryResult
    let previews: CompanionPreviewList

    @Environment(CompanionStore.self) private var companion
    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @State private var isHovered = false

    var body: some View {
        WithPerceptionTracking {
            let action = CompanionResultAction(result, capabilities: companion.capabilities)
            Group {
                if action.isEnabled {
                    Button {
                        action.perform(router: router, player: player, previews: previews)
                    } label: {
                        content(action)
                    }
                    .buttonStyle(.pressable)
                } else {
                    content(action)
                }
            }
            .contextMenu {
                CompanionResultMenuItems(result: result, previews: previews)
            }
            #if os(macOS)
            .background {
                if isHovered && action.isEnabled {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .themeFill(.accent)
                        .padding(-6)
                }
            }
            .onHover { isHovered = $0 }
            #endif
        }
    }

    private func content(_ action: CompanionResultAction) -> some View {
        let isArtist = result.type == .artist
        let alignment: HorizontalAlignment = isArtist ? .center : .leading
        return VStack(alignment: alignment, spacing: 8) {
            CompanionResultArtwork(result: result, indicatorSize: 28)
                .appHoverPlayButton(
                    label: t("companion.discover.preview"),
                    isEnabled: action.route != nil && action.song != nil && !isCurrent
                ) {
                    if let song = action.song { previews.play(song, with: player) }
                }
            VStack(alignment: alignment, spacing: 2) {
                Text(result.title)
                    .font(.tileTitle)
                    .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary))
                    .lineLimit(1)
                    #if os(macOS)
                    .help(result.title)
                    #endif
                if !isArtist, subtitle != nil || result.inLibrary {
                    HStack(spacing: 4) {
                        if let subtitle {
                            Text(subtitle)
                                .lineLimit(1)
                        }
                        if result.inLibrary {
                            CompanionInLibraryMark()
                        }
                    }
                    .font(.tileCaption)
                    .themeForeground(.mutedForeground)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: isArtist ? .center : .leading)
        .contentShape(.rect)
    }

    private var isCurrent: Bool {
        guard let song = result.previewSong else { return false }
        return player.currentSong?.id == song.id
    }

    private var subtitle: String? {
        let parts: [String?] = switch result.type {
        case .album: [result.artist, result.year]
        case .playlist: [result.artist ?? result.trackCount.map { t("companion.explore.songs", count: Int($0)) }]
        default: [result.artist]
        }
        let shown = parts.compactMap { $0?.isEmpty == false ? $0 : nil }
        return shown.isEmpty ? nil : shown.joined(separator: " · ")
    }
}

// MARK: - Top result

/// The first of a search's results that are of several kinds, as a card:
/// a large cover, its kind, title and artist.
struct CompanionTopResultCard: View {
    let result: CompanionDiscoveryResult
    let previews: CompanionPreviewList

    @Environment(CompanionStore.self) private var companion
    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            let capabilities = companion.capabilities
            let action = CompanionResultAction(result, capabilities: capabilities)
            let side: CGFloat = sizeClass == .regular ? 120 : 96
            ZStack(alignment: .topTrailing) {
                Button {
                    action.perform(router: router, player: player, previews: previews)
                } label: {
                    HStack(spacing: 16) {
                        CompanionResultArtwork(result: result, indicatorSize: 28)
                            .frame(width: side, height: side)
                        VStack(alignment: .leading, spacing: 4) {
                            if let kind {
                                Text(kind)
                                    .font(.caption.weight(.medium))
                                    .themeForeground(.mutedForeground)
                            }
                            Text(result.title)
                                .displayFont(.section)
                                .foregroundStyle(Color.primary)
                                .lineLimit(2)
                            if let artist = result.artist, !artist.isEmpty {
                                Text(artist)
                                    .font(.subheadline)
                                    .themeForeground(.mutedForeground)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: AppMetrics.iconButton)
                    }
                    .padding(14)
                    .frame(maxWidth: 560, alignment: .leading)
                    .cardSurface(cornerRadius: 14)
                    .contentShape(.rect)
                }
                .buttonStyle(.pressable)
                .disabled(!action.isEnabled)
                if CompanionResultMenuItems.hasItems(result, capabilities: capabilities) {
                    let label = t("playlist.buttons.options", ["name": result.title])
                    Menu {
                        CompanionResultMenuItems(result: result, previews: previews)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.subheadline.weight(.semibold))
                            .themeForeground(.mutedForeground)
                            .frame(width: AppMetrics.iconButton, height: AppMetrics.iconButton)
                            .contentShape(Circle())
                    }
                    .appButtonMenu()
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .padding(4)
                    .accessibilityLabel(label)
                    .help(label)
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .contextMenu {
                CompanionResultMenuItems(result: result, previews: previews)
            }
        }
    }

    private var kind: String? {
        switch result.type {
        case .album: t("album.headline")
        case .playlist: t("playlist.headline")
        case .artist: t("artist.headline")
        case .track, .station: nil
        }
    }
}
