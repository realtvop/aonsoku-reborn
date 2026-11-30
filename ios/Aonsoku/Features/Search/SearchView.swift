import AonsokuKit
import Perception
import SwiftUI

/// The Search tab. With an empty field it shows the biggest genres to
/// browse; typing searches artists, albums and songs in sections captioned
/// like the web's mobile search, each linking to its full results.
struct SearchView: View {
    /// The field's text once typing pauses.
    @State private var query = ""
    @State private var results: SearchResults?
    @State private var phase = LoadPhase.idle
    @State private var selection = Set<SongRowTag>()

    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(PlayerStore.self) private var player
    @Environment(NetworkMonitor.self) private var network
    @Environment(Localizer.self) private var t
    @Environment(PadNavigationChromeState.self) private var padChrome: PadNavigationChromeState?

    private var usesFullWidthSearchBar: Bool {
        padChrome?.isPadRegular == true
    }

    var body: some View {
        WithPerceptionTracking {
            @AppBindable var router = router
            Group {
                if Self.isSearchable(query) {
                    resultsList
                } else {
                    BrowseGenres()
                }
            }
            .offlineBanner()
            .themedBackground()
            .modifier(SearchNavigationChrome(
                usesFullWidthSearchBar: usesFullWidthSearchBar,
                text: $router.searchText,
                title: t("sidebar.miniSearch"),
                prompt: t("command.inputPlaceholder")
            ) {
                router.submitSearch()
            })
            .appSearchField(
                !usesFullWidthSearchBar, text: $router.searchText, prompt: Text(t("command.inputPlaceholder"))
            ) {
                router.submitSearch()
            }
            .appOnChange(of: router.searchSubmissions) {
                query = trimmedText
            }
            .task(id: trimmedText) {
                // Waits for typing to pause; clearing the field is immediate.
                guard !trimmedText.isEmpty else {
                    query = ""
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                query = trimmedText
            }
            .task(id: query) {
                await search()
            }
        }
    }

    private var trimmedText: String {
        router.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Searches start at three bytes, as on the web, so a single CJK
    /// character searches but a single Latin letter does not.
    static func isSearchable(_ query: String) -> Bool {
        query.utf8.count >= 3
    }

    private var resultsList: some View {
        AppList(selection: $selection) {
            if let results {
                // Artists first, as in Apple Music: a name usually means
                // the artist.
                if !results.artists.isEmpty {
                    Section {
                        ForEach(results.artists) { artist in
                            WithPerceptionTracking {
                                ArtistRow(artist: artist)
                                    .themedRow(plain: true)
                            }
                        }
                    } header: {
                        resultsHeader(t("sidebar.artists"))
                    }
                }
                if !results.albums.isEmpty {
                    Section {
                        ForEach(results.albums) { album in
                            WithPerceptionTracking {
                                AlbumResultRow(album: album)
                                    .themedRow(plain: true)
                            }
                        }
                    } header: {
                        resultsHeader(t("sidebar.albums"), route: .albums(.search(query)))
                    }
                }
                if !results.songs.isEmpty {
                    Section {
                        ForEach(Array(results.songs.enumerated()), id: \.element.id) { index, song in
                            WithPerceptionTracking {
                                SongResultRow(
                                    song: song,
                                    isFirst: index == 0,
                                    isLast: index == results.songs.count - 1
                                )
                                    .themedRow(plain: true)
                                    .tag(SongRowTag(position: index))
                            }
                        }
                    } header: {
                        resultsHeader(t("sidebar.songs"), route: .songs(SongListQuery(search: query)))
                    }
                }
            }
        }
        .listStyle(.plain)
        .appSelectionMenu(forSelectionType: SongRowTag.self) { tags in
            SongSelectionMenuItems(songs: selectedSongs(tags)) { playSelection(tags) }
        } primaryAction: { tags in
            playSelection(tags)
        }
        .scrollDismissesKeyboard(.immediately)
        .loadStates(phase, isEmpty: results?.isEmpty ?? true) {
            Task { await search() }
        } empty: {
            EmptyStateView(title: t("command.noResults"), systemImage: "magnifyingglass")
        }
    }

    private func resultsHeader(_ title: String, route: AppRoute? = nil) -> some View {
        Group {
            if let route {
                NavigationLink(value: route) {
                    TitleDisclosureLabel {
                        Text(title)
                            .textCase(.uppercase)
                            .tracking(0.6)
                    }
                    .font(.caption.weight(.bold))
                    .themeForeground(.mutedForeground)
                    .lineLimit(1)
                }
                .buttonStyle(.touchFeedback)
                .accessibilityAddTraits(.isHeader)
                .accessibilityHint(t("generic.seeMore"))
            } else {
                CaptionHeader(title: title)
            }
        }
        .textCase(nil)
    }

    private func selectedSongs(_ tags: Set<SongRowTag>) -> [Song] {
        let songs = results?.songs ?? []
        return tags.map(\.position).sorted().compactMap { songs.indices.contains($0) ? songs[$0] : nil }
    }

    /// One song plays on its own, as a tap does; several play together.
    private func playSelection(_ tags: Set<SongRowTag>) {
        let songs = selectedSongs(tags)
        if songs.count == 1, let song = songs.first {
            player.play(song: song)
        } else if !songs.isEmpty {
            player.play(songs)
        }
    }

    private func search() async {
        let query = query
        guard Self.isSearchable(query) else {
            results = nil
            phase = .idle
            return
        }
        // Earlier results stay until the new ones arrive.
        phase = .loading
        do {
            let found = try await app.repository.search(query, limit: 6)
            guard !Task.isCancelled else { return }
            results = found
            phase = .loaded
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            results = nil
            phase = .failed(network.isOnline ? error.localizedDescription : t("offline.searchUnavailable"))
        }
    }
}

/// The largest genres as cards, with the full list a tap away.
private struct BrowseGenres: View {
    @State private var genres: [Genre]?

    @Environment(AppModel.self) private var app
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            AppPageScroll {
                if let genres, !genres.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: t("table.columns.genres"), route: .genres)
                            .pageMargins()
                        TileGrid(minimumWidth: 160) {
                            WithPerceptionTracking {
                                ForEach(genres) { genre in
                                    WithPerceptionTracking {
                                        GenreLink(genre: genre)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                }
            }
            .scrollDismissesKeyboard(.immediately)
            .overlay {
                WithPerceptionTracking {
                    if let genres, genres.isEmpty {
                        EmptyStateView(
                            title: t("sidebar.miniSearch"),
                            systemImage: "magnifyingglass",
                            description: t("native.search.description")
                        )
                    }
                }
            }
            .task {
                guard genres == nil else { return }
                let all = (try? await app.repository.genres()) ?? []
                genres = Array(
                    all.sorted {
                        $0.albumCount != $1.albumCount
                            ? $0.albumCount > $1.albumCount
                            : $0.name.localizedStandardCompare($1.name) == .orderedAscending
                    }
                    .prefix(12)
                )
            }
        }
    }
}

/// An album in the results: cover, title, and "Album · Artist".
private struct AlbumResultRow: View {
    let album: Album

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let artworkSize = AppMetrics.rowArtwork()
            NavigationLink(value: AppRoute.album(album)) {
                HStack(spacing: 12) {
                    ArtworkImage(id: album.coverArt, size: .small, cornerRadius: Layout.rowArtworkRadius)
                        .detailZoomSource(.album(album.id), cornerRadius: Layout.rowArtworkRadius)
                        .frame(width: artworkSize, height: artworkSize)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(album.name)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            if album.explicitStatus == .explicit {
                                ExplicitBadge()
                            }
                        }
                        HStack(spacing: 4) {
                            Text("\(t("album.headline")) · \(album.artistLine)")
                                .lineLimit(1)
                            AlbumCacheBadge(albumId: album.id)
                        }
                        .font(.footnote)
                        .themeForeground(.mutedForeground)
                    }
                }
            }
            .listRowSeparator(.hidden)
            .compactRowInsets(vertical: 4)
            .contextMenu {
                AlbumMenuItems(album: album)
            }
        }
    }
}

/// A song in the results, which plays on its own when tapped.
private struct SongResultRow: View {
    let song: Song
    var isFirst = false
    var isLast = false

    @Environment(PlayerStore.self) private var player

    var body: some View {
        WithPerceptionTracking {
            SongRow(song: song, isFirst: isFirst, isLast: isLast) {
                player.play(song: song)
            }
        }
    }
}

/// Gives regular-width iPad and a Mac window a full-width field below the
/// navigation bar or toolbar.
private struct SearchNavigationChrome: ViewModifier {
    let usesFullWidthSearchBar: Bool
    @Binding var text: String
    let title: String
    let prompt: String
    let onSubmit: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if usesFullWidthSearchBar {
            content
                .appSafeAreaBar(edge: .top) {
                    FullWidthSearchBar(text: $text, prompt: prompt, onSubmit: onSubmit)
                }
                .padListNavigationChrome(title, displayMode: .inline)
        } else {
            content.padListNavigationChrome(title)
        }
    }
}

/// Full-width search field used on iPadOS regular-width layouts and on a Mac
/// instead of the compact navigation bar search pill.
private struct FullWidthSearchBar: View {
    @Binding var text: String
    let prompt: String
    let onSubmit: () -> Void

    @FocusState private var isFocused: Bool
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.medium))
                    .themeForeground(.mutedForeground)
                TextField(prompt, text: $text)
                    .textFieldStyle(.plain)
                    .focused($isFocused)
                    .autocorrectionDisabled()
                    .appAutocapitalization(.never)
                    .submitLabel(.search)
                    .onSubmit(onSubmit)
                    .accessibilityLabel(prompt)
                if !text.isEmpty {
                    Button {
                        text = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .themeForeground(.mutedForeground)
                            .contentShape([.interaction, .hoverEffect], Circle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel(t("generic.clear"))
                    .help(t("generic.clear"))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.capsule)
            .onTapGesture {
                isFocused = true
            }
            .appInteractiveGlass(in: .capsule)
            .pageMargins()
            .padding(.top, 8)
            .padding(.bottom, 12)
            .task(id: router.searchFocusRequests) {
                if router.takeSearchFocusRequest() { isFocused = true }
            }
        }
    }
}
