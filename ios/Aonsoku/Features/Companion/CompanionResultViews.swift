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
        supportsInstantPreview ? sourceSong() : nil
    }

    /// The result as a song that plays from its source. What it leaves out
    /// comes from `parent`, the album whose page lists it.
    func sourceSong(of parent: CompanionDiscoveryResult? = nil) -> Song {
        let album = parent.flatMap { $0.type == .album ? $0 : nil }
        return CompanionPreviewSong.song(
            mediaPath: previewPath ?? "/v1/discovery/preview?provider=\(provider)&externalId="
                + (externalId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? externalId),
            title: title, artist: artist ?? album?.artist,
            artistId: CompanionPreviewSong.itemId(
                provider: provider, kind: .artist, externalId: artistId ?? (artist == nil ? album?.artistId : nil)
            ),
            album: self.album ?? album?.title,
            albumId: CompanionPreviewSong.itemId(
                provider: provider, kind: .album, externalId: albumId ?? album?.externalId
            ),
            duration: durationSec, artworkPath: artworkUrl ?? album?.artworkUrl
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

    /// The album page of a track, when there is one.
    func albumRoute(for result: CompanionDiscoveryResult) -> AppRoute? {
        guard let id = result.albumId else { return nil }
        return route(provider: result.provider, kind: .album, externalId: id)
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
    let request: Binding<CompanionTriggerRequest?>

    func callAsFunction(_ result: CompanionDiscoveryResult) {
        request.wrappedValue = CompanionTriggerRequest(discoveryResult: result)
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
            content.companionDownloads($request, id: id)
        }
    }
}

extension View {
    /// The same with the page's own state, for a page whose toolbar asks too.
    func companionDownloads(_ request: Binding<CompanionTriggerRequest?>, id: UUID) -> some View {
        environment(\.companionDownload, CompanionDownloadAction(id: id, request: request))
            .sheet(item: request) { request in
                CompanionTriggerSheet(request: request)
            }
    }
}

/// What a result does when it is tapped: it opens its page when its provider
/// has one, otherwise it plays: the library's file or its preview.
struct CompanionResultAction {
    let route: AppRoute?
    let song: Song?

    @MainActor
    init(_ result: CompanionDiscoveryResult, companion: CompanionStore) {
        route = companion.capabilities?.route(for: result)
        song = companion.song(for: result)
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

// MARK: - Artwork

/// A result's cover, round for artists, with the icon of its source in the
/// corner unless the library has the song. It shows the equalizer while the
/// song plays and a spinner while it buffers.
struct CompanionResultArtwork: View {
    let result: CompanionDiscoveryResult
    var size: ArtworkSize = .medium
    var indicatorSize: CGFloat = 24
    var artworkShadow: ArtworkShadow?

    @Environment(CompanionStore.self) private var companion
    @Environment(PlayerStore.self) private var player

    var body: some View {
        WithPerceptionTracking {
            let isRound = result.type == .artist
            let song = companion.song(for: result)
            ArtworkImage(
                id: result.coverId, size: size, isCircular: isRound, placeholder: result.symbol,
                artworkShadow: artworkShadow
            )
                .overlay {
                    WithPerceptionTracking {
                        if let song, player.currentSong?.id == song.id {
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
                .overlay {
                    if companion.librarySong(for: result) == nil {
                        CompanionPreviewBadge(provider: result.provider)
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
/// song), then Add to Library and a menu at the end for the rest. In a list,
/// swipes queue it and add it.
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

    var body: some View {
        WithPerceptionTracking {
            let action = CompanionResultAction(result, companion: companion)
            let hasMenu = CompanionItemMenuItems.hasItems(result, companion: companion)
            let addItem = companion.addItem(for: result)
            ZStack(alignment: .trailing) {
                primary(action, buttons: (hasMenu ? 1 : 0) + (addItem == nil ? 0 : 1))
                HStack(spacing: 0) {
                    if let addItem {
                        CompanionAddButton(item: addItem)
                    }
                    if hasMenu {
                        menuButton
                    }
                }
            }
            .contextMenu {
                CompanionResultMenuItems(result: result)
            }
            .modifier(CompanionListRowStyle(isEnabled: isListRow, song: action.song, result: result))
        }
    }

    @ViewBuilder
    private func primary(_ action: CompanionResultAction, buttons: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let label = content
            .padding(.leading, 8)
            .padding(.trailing, buttons > 0 ? AppMetrics.iconButton * CGFloat(buttons) + 4 : 8)
            .frame(minHeight: AppMetrics.rowHeight)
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
            if result.inLibrary, companion.addItem(for: result) == nil {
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
            CompanionResultMenuItems(result: result)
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
        .contentShape([.interaction, .hoverEffect], Circle())
        .hoverEffect(.highlight)
        .frame(width: AppMetrics.iconButton, height: AppMetrics.iconButton)
        .accessibilityLabel(label)
    }

    private var isCurrent: Bool {
        guard let song = companion.song(for: result) else { return false }
        return player.currentSong?.id == song.id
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

/// The insets, background and swipe actions of a result row in a `List`.
private struct CompanionListRowStyle: ViewModifier {
    let isEnabled: Bool
    let song: Song?
    let result: CompanionDiscoveryResult

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            if isEnabled {
                content
                    .listRowSeparator(.hidden)
                    .compactRowInsets(vertical: 2, trailingInset: 8)
                    .themedRow(plain: true)
                    .appSwipeActions(edge: .leading, allowsFullSwipe: true) {
                        if let song { EnqueueSwipeActions(songs: [song]) }
                    }
                    .appSwipeActions(edge: .trailing, allowsFullSwipe: true) {
                        CompanionAddSwipeAction(result: result)
                    }
            } else {
                content
            }
        }
    }
}

/// Add to Library for a row's trailing swipe.
struct CompanionAddSwipeAction: View {
    let result: CompanionDiscoveryResult

    @Environment(CompanionStore.self) private var companion

    var body: some View {
        WithPerceptionTracking {
            if let item = companion.addItem(for: result) {
                if companion.addState(of: item) != .ready {
                    CompanionAddMenuItem(item: item)
                        .tint(.accentColor)
                }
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

    var body: some View {
        WithPerceptionTracking {
            let action = CompanionResultAction(result, companion: companion)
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
                CompanionResultMenuItems(result: result)
            }
        }
    }

    private func content(_ action: CompanionResultAction) -> some View {
        let isArtist = result.type == .artist
        let alignment: HorizontalAlignment = isArtist ? .center : .leading
        return VStack(alignment: alignment, spacing: 8) {
            CompanionResultArtwork(result: result, indicatorSize: 28)
            VStack(alignment: alignment, spacing: 2) {
                Text(result.title)
                    .font(.tileTitle)
                    .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary))
                    .lineLimit(1)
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
        guard let song = companion.song(for: result) else { return false }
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
            let action = CompanionResultAction(result, companion: companion)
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
                if CompanionItemMenuItems.hasItems(result, companion: companion) {
                    let label = t("playlist.buttons.options", ["name": result.title])
                    Menu {
                        CompanionResultMenuItems(result: result)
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
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .contextMenu {
                CompanionResultMenuItems(result: result)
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
