import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

// MARK: - Item

/// A provider's album, artist or playlist page, laid out as an album's: the
/// cover over a band of its color, the kind, title and artist, the year,
/// song count and quality, Play and Download, the note, then its tracks as
/// numbered rows and its other sections as on the landing.
struct CompanionItemView: View {
    let provider: String
    let kind: CompanionLookupKind
    let externalId: String

    @State private var page: CompanionItemPage?
    @State private var failure: CompanionFailure?
    @State private var palette: ArtworkPalette?
    @State private var headerHeight: CGFloat = 360

    @Environment(AppModel.self) private var app
    @Environment(CompanionStore.self) private var companion
    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @Environment(\.themeContext) private var theme
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        WithPerceptionTracking {
            AppList {
                if let page {
                    content(page)
                }
            }
            .appPlainListStyle()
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
            .appRefreshable { await load() }
            .task { if page == nil { await load() } }
            .companionDownloads()
        }
    }

    @ViewBuilder
    private func content(_ page: CompanionItemPage) -> some View {
        let item = page.item
        let tracks = page.sections.first { $0.layout == .list || $0.layout == .chart }
        let previews = CompanionPreviewList(
            songs: tracks?.items.compactMap(\.previewSong) ?? [], sourceName: item.title
        )
        let margin = Layout.margin(sizeClass)
        header(item, previews: previews)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                headerHeight = height
            }
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        if sizeClass != .regular, hasActions(item, previews: previews) {
            ItemActions(item: item, previews: previews, alignment: .center)
                .listRowInsets(EdgeInsets(top: 8, leading: margin, bottom: 12, trailing: margin))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
        if let note = item.rpcDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            AboutCard(title: t("album.info.about", ["name": item.title]), text: AttributedString(note))
                .pageMargins()
                .companionListBlock(top: 8, bottom: 16)
        }
        if let tracks {
            if page.sections.count > 1 {
                CompanionSectionHeader(title: tracks.title, subtitle: tracks.subtitle)
                    .pageMargins()
                    .companionListBlock(top: 8, bottom: 4)
            }
            ForEach(tracks.items.entries) { entry in
                WithPerceptionTracking {
                    CompanionResultRow(
                        result: entry.result,
                        previews: previews,
                        leading: leading(entry, of: tracks, in: item),
                        isListRow: true
                    )
                }
            }
        }
        ForEach(page.sections.filter { $0.rowId != tracks?.rowId }, id: \.rowId) { section in
            WithPerceptionTracking {
                CompanionSectionView(section: section)
                    .companionListBlock(top: 24, bottom: 8)
            }
        }
    }

    /// The band's colors in the page's first frame, from the cover the
    /// user tapped, until the palette task reports.
    private var shownPalette: ArtworkPalette? {
        palette ?? page?.item.coverId.flatMap { app.artwork.immediatePalette(for: $0) }
    }

    private func header(_ item: CompanionDiscoveryResult, previews: CompanionPreviewList) -> some View {
        DetailHeader(
            kind: kindTitle(item),
            title: item.title,
            metadata: metadata(item),
            palette: shownPalette,
            drawsBand: false
        ) {
            ArtworkImage(
                id: item.coverId, size: .large, isCircular: item.type == .artist, placeholder: item.symbol
            )
        } subtitle: {
            artistLink(item)
                .font(.title3)
                .lineLimit(2)
        } actions: {
            if hasActions(item, previews: previews) {
                ItemActions(item: item, previews: previews, alignment: .leading)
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

    private func kindTitle(_ item: CompanionDiscoveryResult) -> String {
        switch item.type {
        case .album: t("album.headline")
        case .playlist: t("playlist.headline")
        case .artist: t("artist.headline")
        case .track, .station: t("companion.discover.type.\(item.type.rawValue)")
        }
    }

    /// The year, song count, quality and whether it is in the library, as
    /// the web's header badges.
    private func metadata(_ item: CompanionDiscoveryResult) -> [MetadataItem] {
        var items: [MetadataItem] = []
        if let year = item.year { items.append(MetadataItem(text: year)) }
        if let count = item.trackCount, count > 0 {
            items.append(MetadataItem(text: t("companion.explore.songs", count: Int(count))))
        }
        if let quality = item.qualityHint, !quality.isEmpty { items.append(MetadataItem(text: quality)) }
        if item.inLibrary { items.append(MetadataItem(text: t("companion.discover.inLibrary"))) }
        return items
    }

    private func hasActions(_ item: CompanionDiscoveryResult, previews: CompanionPreviewList) -> Bool {
        !previews.songs.isEmpty || companion.capabilities?.canDownload(item) == true
    }

    /// An album's tracks are numbered without covers, a chart's ranked.
    private func leading(
        _ entry: CompanionEntry, of tracks: CompanionSection, in item: CompanionDiscoveryResult
    ) -> CompanionRowLeading {
        if item.type == .album {
            return .number(entry.result.trackNumber.map { Int($0) } ?? entry.index + 1)
        }
        return tracks.layout == .chart ? .ranked(entry.index + 1) : .artwork
    }

    private func load() async {
        do {
            page = try await companion.itemPage(provider: provider, kind: kind, externalId: externalId)
            failure = nil
        } catch let error as CompanionFailure {
            if !error.isCancellation { failure = error }
        } catch {
            failure = CompanionFailure(error)
        }
    }
}

/// Play, for the tracks' previews, and Download, as glass capsules.
private struct ItemActions: View {
    let item: CompanionDiscoveryResult
    let previews: CompanionPreviewList
    let alignment: Alignment

    @Environment(CompanionStore.self) private var companion
    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t
    @Environment(\.companionDownload) private var download

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 12) {
                if !previews.songs.isEmpty {
                    PlayButton(label: t("companion.explore.play")) {
                        player.playCompanionPreviews(previews.songs, startingAt: 0, sourceName: previews.sourceName)
                    }
                }
                if let download, companion.capabilities?.canDownload(item) == true {
                    Button {
                        download(item)
                    } label: {
                        Label(t("companion.discover.download"), systemImage: "arrow.down.circle")
                            .labelStyle(.titleAndIcon)
                            .font(.title3.weight(.semibold))
                            .lineLimit(1)
                            .frame(minHeight: 30)
                    }
                    .appGlassButtonStyle()
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .contentShape(.hoverEffect, Capsule())
                    .hoverEffect(.lift)
                }
            }
            .frame(maxWidth: .infinity, alignment: alignment)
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
        CompanionPreviewList(songs: section.items.compactMap(\.previewSong), sourceName: section.title)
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
