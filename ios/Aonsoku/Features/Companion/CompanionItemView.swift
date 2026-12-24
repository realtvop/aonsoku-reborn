import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

// MARK: - Item

/// A provider's album, artist or playlist page, laid out as the library's
/// own: an album's header over a band of its cover's color, or a playlist's
/// or an artist's, Shuffle, Play and Add to Library, the note, then the songs
/// as the library's rows and the other sections as on the landing. Songs the
/// library has play their own file and the others play from the source, in
/// one queue.
struct CompanionItemView: View {
    let provider: String
    let kind: CompanionLookupKind
    let externalId: String

    @State private var page: CompanionItemPage?
    @State private var failure: CompanionFailure?
    /// `libraryArrivals` when the page was loaded.
    @State private var loadedArrivals: Int?
    @State private var palette: ArtworkPalette?
    @State private var headerHeight: CGFloat = 360
    @State private var selection = Set<SongRowTag>()
    @State private var downloadRequest: CompanionTriggerRequest?
    @State private var downloadId = UUID()

    @Environment(AppModel.self) private var app
    @Environment(CompanionStore.self) private var companion
    @Environment(PlayerStore.self) private var player
    @Environment(ToastCenter.self) private var toasts
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @Environment(\.themeContext) private var theme
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            let songs = songs
            AppList(selection: $selection) {
                if let page {
                    content(page, songs: songs)
                }
            }
            .appSelectableListStyle()
            .environment(\.defaultMinListRowHeight, 0)
            .appSelectionMenu(forSelectionType: SongRowTag.self) { tags in
                CompanionSelectionMenuItems(songs: selected(tags, in: songs)) {
                    playFirst(of: tags, in: songs)
                }
                .environment(\.companionDownload, download)
            } primaryAction: { tags in
                playFirst(of: tags, in: songs)
            }
            .overlay {
                WithPerceptionTracking {
                    if page == nil, let failure {
                        ErrorStateView(message: failure.message(t)) { Task { await load() } }
                    } else if page == nil {
                        LoadingStateView()
                    }
                }
            }
            .artworkPalette(page?.item.coverId, into: $palette)
            .detailBand(shownPalette, headerHeight: headerHeight)
            .themedBackground()
            .padPageTitle(page?.item.title)
            .scrollRevealedTitle(
                page?.item.title ?? "",
                threshold: sizeClass == .regular ? 200 : 290,
                headerIsDark: theme.palette.isDark
            )
            .appPageAction {
                WithPerceptionTracking {
                    Menu {
                        if let item = page?.item {
                            CompanionItemMenuItems(result: item, songs: songs.filter(\.isPlayable).map(\.song))
                                .environment(\.companionDownload, download)
                        }
                    } label: {
                        Label(
                            t("playlist.buttons.options", ["name": page?.item.title ?? ""]),
                            systemImage: "ellipsis"
                        )
                    }
                    .disabled(page == nil)
                }
            }
            .appRefreshable { await load() }
            // Again once something added is in the library.
            .task(id: companion.libraryArrivals) {
                if page == nil || loadedArrivals != companion.libraryArrivals { await load() }
            }
            .companionDownloads($downloadRequest, id: downloadId)
        }
    }

    private var download: CompanionDownloadAction {
        CompanionDownloadAction(id: downloadId, request: $downloadRequest)
    }

    /// The page's songs: its first list.
    private var tracks: CompanionSection? {
        page?.sections.first { $0.layout == .list || $0.layout == .chart }
    }

    private var songs: [CompanionSong] {
        guard let page, let tracks else { return [] }
        return companion.songs(tracks.items, of: page.item)
    }

    @ViewBuilder
    private func content(_ page: CompanionItemPage, songs: [CompanionSong]) -> some View {
        let item = page.item
        let addItem = companion.addItem(for: item)
        let hasActions = songs.contains(where: \.isPlayable) || addItem != nil
        VStack(alignment: .leading, spacing: 0) {
            header(item, songs: songs, hasActions: hasActions)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { height in
                    headerHeight = height
                }
            if sizeClass != .regular, hasActions {
                playButtons(item, songs: songs)
                    .pageMargins()
                    .padding(.top, 16)
            }
            if let note = item.rpcDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                AboutCard(title: t("album.info.about", ["name": item.title]), text: AttributedString(note))
                    .pageMargins()
                    .padding(.top, 24)
            }
        }
        .padding(.bottom, 20)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .appSelectionDisabled()
        if let tracks {
            if page.sections.count > 1 {
                CompanionSectionHeader(title: tracks.title, subtitle: tracks.subtitle)
                    .pageMargins()
                    .companionListBlock(top: 8, bottom: 4)
                    .appSelectionDisabled()
            }
            ForEach(songs) { entry in
                WithPerceptionTracking {
                    let tag = SongRowTag(position: entry.id)
                    SongRow(
                        song: entry.song,
                        leading: leading(entry, of: tracks, in: item),
                        subtitle: showsArtist(entry, in: item) ? .artist : .none,
                        isFirst: entry.id == 0,
                        isLast: entry.id == songs.count - 1,
                        isSelected: selection.contains(tag),
                        source: entry
                    ) {
                        play(entry, in: songs)
                    }
                    .listRowBackground(Color.clear)
                    .tag(tag)
                }
            }
        }
        ForEach(page.sections.filter { $0.rowId != tracks?.rowId }, id: \.rowId) { section in
            WithPerceptionTracking {
                CompanionSectionView(section: section)
                    .companionListBlock(top: 24, bottom: 8)
                    .appSelectionDisabled()
            }
        }
    }

    /// The band's colors in the page's first frame, from the cover the
    /// user tapped, until the palette task reports.
    private var shownPalette: ArtworkPalette? {
        palette ?? page?.item.coverId.flatMap { app.artwork.immediatePalette(for: $0) }
    }

    // MARK: - Header

    @ViewBuilder
    private func header(_ item: CompanionDiscoveryResult, songs: [CompanionSong], hasActions: Bool) -> some View {
        if item.type == .album {
            AlbumHeader(title: item.title) {
                #if os(macOS)
                CompanionResultArtwork(result: item, size: .large)
                #else
                CompanionResultArtwork(
                    result: item, size: .large, artworkShadow: ArtworkShadow(opacity: 0.22, radius: 20, y: 10)
                )
                #endif
            } artist: {
                artistLink(item)
            } details: {
                Text(details(item).joined(separator: " · "))
            } actions: {
                if hasActions { playButtons(item, songs: songs) }
            }
            .environment(\.colorScheme, theme.palette.isDark ? .dark : .light)
        } else {
            DetailHeader(
                kind: t(item.type == .artist ? "artist.headline" : "playlist.headline"),
                title: item.title,
                metadata: details(item).map { MetadataItem(text: $0) },
                palette: shownPalette,
                drawsBand: false
            ) {
                CompanionResultArtwork(result: item, size: .large)
            } subtitle: {
                artistLink(item)
                    .font(.title3)
                    .lineLimit(2)
            } actions: {
                if hasActions { playButtons(item, songs: songs) }
            }
        }
    }

    @ViewBuilder
    private func artistLink(_ item: CompanionDiscoveryResult) -> some View {
        if let artist = item.artist, !artist.isEmpty {
            if let route = companion.capabilities?.artistRoute(for: item) {
                Button {
                    router.navigate(to: route)
                } label: {
                    Text(artist)
                        .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .foregroundStyle(.tint)
            } else {
                Text(artist)
                    .foregroundStyle(Color.primary.opacity(0.8))
            }
        }
    }

    /// The year, song count, quality and whether it is in the library, as
    /// the web's header badges.
    private func details(_ item: CompanionDiscoveryResult) -> [String] {
        var items: [String] = []
        if let year = item.year { items.append(year) }
        if let count = item.trackCount, count > 0 {
            items.append(t("companion.explore.songs", count: Int(count)))
        }
        if let quality = item.qualityHint, !quality.isEmpty { items.append(quality) }
        if item.inLibrary { items.append(t("companion.discover.inLibrary")) }
        return items
    }

    private func playButtons(_ item: CompanionDiscoveryResult, songs: [CompanionSong]) -> some View {
        let playable = songs.filter(\.isPlayable)
        return PlayShuffleButtons(
            canPlay: !playable.isEmpty,
            canShuffle: playable.count > 1,
            alignment: sizeClass == .regular ? .leading : .center
        ) {
            if let first = playable.first { play(first, in: songs) }
        } shuffle: {
            player.shuffleCompanionPreviews(playable.map(\.song), sourceName: item.title)
        } trailing: {
            if let addItem = companion.addItem(for: item) {
                CompanionAddButton(item: addItem, symbolSize: 22, side: 48)
            } else {
                ActionSpacer()
            }
        }
    }

    // MARK: - Songs

    /// An album's tracks are numbered without covers; the others show them.
    private func leading(
        _ entry: CompanionSong, of tracks: CompanionSection, in item: CompanionDiscoveryResult
    ) -> SongRowLeading {
        guard item.type == .album else { return .artwork }
        return .number(entry.result.trackNumber.map { Int($0) } ?? entry.id + 1)
    }

    /// An album's rows name the artist only where it is another.
    private func showsArtist(_ entry: CompanionSong, in item: CompanionDiscoveryResult) -> Bool {
        item.type != .album || entry.song.artistLine != (item.artist ?? "")
    }

    /// Plays every song that can play, from this one.
    private func play(_ entry: CompanionSong, in songs: [CompanionSong]) {
        let playable = songs.filter(\.isPlayable)
        guard let index = playable.firstIndex(where: { $0.id == entry.id }) else {
            toasts.show(.key("companion.explore.notPlayable"))
            return
        }
        player.playCompanionPreviews(playable.map(\.song), startingAt: index, sourceName: page?.item.title)
    }

    private func selected(_ tags: Set<SongRowTag>, in songs: [CompanionSong]) -> [CompanionSong] {
        tags.map(\.position).sorted().compactMap { songs.indices.contains($0) ? songs[$0] : nil }
    }

    private func playFirst(of tags: Set<SongRowTag>, in songs: [CompanionSong]) {
        guard let first = selected(tags, in: songs).first else { return }
        play(first, in: songs)
    }

    private func load() async {
        let arrivals = companion.libraryArrivals
        do {
            page = try await companion.itemPage(provider: provider, kind: kind, externalId: externalId)
            failure = nil
            loadedArrivals = arrivals
        } catch let error as CompanionFailure {
            if !error.isCancellation { failure = error }
        } catch {
            failure = CompanionFailure(error)
        }
    }
}

// MARK: - Feed

/// A section's See All: its feed page by page, as a grid of tiles or as
/// rows, chart positions numbered. The next page loads as the end comes
/// into view; its items join the section with the same id.
struct CompanionFeedView: View {
    let more: CompanionSectionMore

    @State private var sections: [CompanionSection] = []
    @State private var title: String?
    @State private var nextCursor: String?
    @State private var isLoaded = false
    @State private var isLoadingMore = false
    @State private var failure: CompanionFailure?

    @Environment(CompanionStore.self) private var companion
    @Environment(Localizer.self) private var t

    /// How near the end an item that comes into view loads the next page.
    private static let prefetch = 6

    var body: some View {
        WithPerceptionTracking {
            Group {
                if isRowFeed {
                    rows
                } else {
                    tiles
                }
            }
            .overlay {
                WithPerceptionTracking {
                    if !isLoaded, let failure {
                        ErrorStateView(message: failure.message(t)) { Task { await load() } }
                    } else if !isLoaded {
                        LoadingStateView()
                    } else if sections.allSatisfy(\.items.isEmpty) {
                        EmptyStateView(title: t("companion.explore.nothing"), systemImage: "music.note.list")
                    }
                }
            }
            .appRefreshable { await load() }
            .task { if !isLoaded { await load() } }
            .companionDownloads()
            .themedBackground()
            .padListNavigationChrome(pageTitle)
        }
    }

    /// Every section is a list or a chart.
    private var isRowFeed: Bool {
        !sections.isEmpty && sections.allSatisfy { $0.layout == .list || $0.layout == .chart }
    }

    private var rows: some View {
        AppList {
            ForEach(sections, id: \.rowId) { section in
                WithPerceptionTracking {
                    let previews = previews(of: section)
                    if sections.count > 1 {
                        CompanionSectionHeader(title: section.title, subtitle: section.subtitle)
                            .pageMargins()
                            .companionListBlock(top: 16, bottom: 4)
                    }
                    ForEach(section.items.entries) { entry in
                        WithPerceptionTracking {
                            CompanionResultRow(
                                result: entry.result,
                                previews: previews,
                                leading: section.layout == .chart ? .ranked(entry.index + 1) : .artwork,
                                isListRow: true
                            )
                            .onAppear { loadMoreIfNeeded(at: entry, in: section) }
                        }
                    }
                }
            }
            if isLoadingMore {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .companionListBlock(top: 12, bottom: 12)
            }
        }
        .appPlainListStyle()
    }

    private var tiles: some View {
        AppPageScroll {
            LazyVStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                ForEach(sections, id: \.rowId) { section in
                    WithPerceptionTracking {
                        let previews = previews(of: section)
                        VStack(alignment: .leading, spacing: 12) {
                            if sections.count > 1 {
                                CompanionSectionHeader(title: section.title, subtitle: section.subtitle)
                                    .pageMargins()
                            }
                            switch section.layout {
                            case .shelf, .grid:
                                CompanionTileGrid(entries: section.items.entries, previews: previews) { entry in
                                    loadMoreIfNeeded(at: entry, in: section)
                                }
                            case .list, .chart:
                                CompanionRowGrid(
                                    entries: section.items.entries, previews: previews,
                                    ranked: section.layout == .chart
                                ) { entry in
                                    loadMoreIfNeeded(at: entry, in: section)
                                }
                            }
                        }
                    }
                }
                if isLoadingMore {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }

    private func previews(of section: CompanionSection) -> CompanionPreviewList {
        companion.previews(section.items, sourceName: section.title)
    }

    private var pageTitle: String {
        if sections.count == 1 { return sections[0].title }
        return title ?? t("companion.explore.feeds.\(more.feed)")
    }

    /// Loads the next page once an item near the end of the last section
    /// comes into view.
    private func loadMoreIfNeeded(at entry: CompanionEntry, in section: CompanionSection) {
        guard nextCursor != nil, !isLoadingMore, section.id == sections.last?.id,
              entry.index >= section.items.count - Self.prefetch
        else { return }
        Task { await loadMore() }
    }

    private func load() async {
        do {
            let page = try await companion.feedPage(more)
            sections = []
            nextCursor = nil
            append(page)
            isLoaded = true
            failure = nil
        } catch let error as CompanionFailure {
            if !error.isCancellation { failure = error }
        } catch {
            failure = CompanionFailure(error)
        }
    }

    private func loadMore() async {
        guard let cursor = nextCursor, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        if let page = try? await companion.feedPage(more, cursor: cursor) { append(page) }
    }

    private func append(_ page: CompanionFeedPage) {
        title = title ?? page.title
        nextCursor = page.nextCursor
        for section in page.sections {
            if let index = sections.firstIndex(where: { $0.id == section.id }) {
                let known = sections[index]
                sections[index] = CompanionSection(
                    feed: known.feed, id: known.id, items: known.items + section.items, layout: known.layout,
                    more: nil, provider: known.provider, subtitle: known.subtitle, title: known.title
                )
            } else {
                sections.append(section)
            }
        }
    }
}
