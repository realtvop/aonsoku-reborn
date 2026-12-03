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
    @FocusState private var resultsFocused: Bool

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
                prompt: t("command.inputPlaceholder"),
                onMoveDown: moveIntoResults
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
            .onAppear(perform: resumeSearch)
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
            // Rows go by their position, so they are other songs now.
            .appOnChange(of: query) { selection.removeAll() }
        }
    }

    private var trimmedText: String {
        router.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Down Arrow in the field selects the first song and moves the keyboard to the list.
    private func moveIntoResults() {
        guard let results, !results.songs.isEmpty else { return }
        selection = [SongRowTag(position: 0)]
        resultsFocused = true
    }

    /// The page is built anew when it opens again, as a Mac section is, but
    /// the field's text stays in the router: its search starts at once,
    /// showing the last results meanwhile, rather than the genres for a
    /// typing pause.
    private func resumeSearch() {
        guard query.isEmpty, Self.isSearchable(trimmedText) else { return }
        query = trimmedText
        if let last = router.lastSearch, last.query == query {
            results = last.results
            phase = .loaded
        }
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
                    resultsSection(t("sidebar.artists"), isFirst: true) {
                        ForEach(results.artists) { artist in
                            WithPerceptionTracking {
                                ArtistRow(artist: artist)
                                    .themedRow(plain: true)
                            }
                        }
                    }
                }
                if !results.albums.isEmpty {
                    resultsSection(
                        t("sidebar.albums"),
                        route: .albums(AlbumListQuery(filter: .search(query))),
                        isFirst: results.artists.isEmpty
                    ) {
                        ForEach(results.albums) { album in
                            WithPerceptionTracking {
                                AlbumRow(album: album, namesKind: true)
                                    .themedRow(plain: true)
                            }
                        }
                    }
                }
                if !results.songs.isEmpty {
                    resultsSection(
                        t("sidebar.songs"),
                        route: .songs(SongListQuery(search: query)),
                        isFirst: results.artists.isEmpty && results.albums.isEmpty
                    ) {
                        ForEach(Array(results.songs.enumerated()), id: \.element.id) { index, song in
                            WithPerceptionTracking {
                                let tag = SongRowTag(position: index)
                                SongResultRow(
                                    song: song,
                                    isFirst: index == 0,
                                    isLast: index == results.songs.count - 1,
                                    isSelected: selection.contains(tag)
                                )
                                    .themedRow(plain: true)
                                    .tag(tag)
                            }
                        }
                    }
                }
            }
        }
        .appSelectableListStyle()
        #if os(macOS)
        // Captions are rows here, only as tall as their text.
        .environment(\.defaultMinListRowHeight, 0)
        .focused($resultsFocused)
        #endif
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

    /// One kind of result under its caption. A Mac list floats a section's
    /// header as a group row, pinned under the field with a hairline below
    /// it, so there the caption is a row of its own that scrolls with the
    /// results, as the web's does.
    @ViewBuilder
    private func resultsSection<Rows: View>(
        _ title: String,
        route: AppRoute? = nil,
        isFirst: Bool,
        @ViewBuilder rows: () -> Rows
    ) -> some View {
        #if os(macOS)
        resultsHeader(title, route: route)
            .padding(.top, isFirst ? 0 : 24)
            .padding(.bottom, 6)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .selectionDisabled()
        rows()
        #else
        Section {
            rows()
        } header: {
            resultsHeader(title, route: route)
        }
        #endif
    }

    private func resultsHeader(_ title: String, route: AppRoute? = nil) -> some View {
        Group {
            if let route {
                AppNavigationLink(route: route) {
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
        #if os(macOS)
        // In line with the search field and the rows' covers.
        .pageMargins()
        #endif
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
            router.lastSearch = (query, found)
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

/// A song in the results, which plays on its own when tapped.
private struct SongResultRow: View {
    let song: Song
    var isFirst = false
    var isLast = false
    var isSelected = false

    @Environment(PlayerStore.self) private var player
    #if os(macOS)
    @State private var width: CGFloat = 0
    #endif

    var body: some View {
        WithPerceptionTracking {
            SongRow(song: song, layout: layout, isFirst: isFirst, isLast: isLast, isSelected: isSelected) {
                player.play(song: song)
            }
            #if os(macOS)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            #endif
        }
    }

    /// On a wide Mac window the album shows beside the title, as in the Songs list.
    private var layout: SongRowLayout {
        #if os(macOS)
        guard width >= 640 else { return .stacked }
        return .columns(artistWidth: (width * 0.22).rounded())
        #else
        return .stacked
        #endif
    }
}

/// Gives regular-width iPad and a Mac window a full-width search field.
private struct SearchNavigationChrome: ViewModifier {
    private static let sidebarToolbarRowHeight: CGFloat = 56

    let usesFullWidthSearchBar: Bool
    @Binding var text: String
    let title: String
    let prompt: String
    var onMoveDown: (() -> Void)?
    let onSubmit: () -> Void

    #if os(iOS)
    @Environment(PadNavigationChromeState.self) private var padChrome: PadNavigationChromeState?
    @Environment(Router.self) private var router

    private var usesSidebarHeader: Bool {
        if #available(iOS 26, *) {
            return padChrome?.isSidebarShown == true && router.path(for: .search).isEmpty
        }
        return false
    }

    private var hidesPadNavigationBar: Bool {
        if #available(iOS 26, *) {
            return padChrome?.isPadRegular == true && router.path(for: .search).isEmpty
        }
        return false
    }
    #else
    private let usesSidebarHeader = false
    private let hidesPadNavigationBar = false
    #endif

    @ViewBuilder
    func body(content: Content) -> some View {
        if usesFullWidthSearchBar {
            WithPerceptionTracking {
                let usesSidebarHeader = self.usesSidebarHeader
                let page = stable(content)
                    .appSafeAreaBar(edge: .top) {
                        FullWidthSearchBar(
                            text: $text, prompt: prompt, takesFocusRequests: true,
                            toolbarRowHeight: usesSidebarHeader ? Self.sidebarToolbarRowHeight : nil,
                            onSubmit: onSubmit, onMoveDown: onMoveDown
                        )
                    }
                #if os(iOS)
                page.padListNavigationChrome(
                    title, displayMode: .inline,
                    navigationBarVisibility: hidesPadNavigationBar ? .hidden : .visible
                )
                #else
                // The toolbar shows no titles, so the heading goes in its
                // band as on the other sidebar pages. The iPad's bar shows it.
                page.padSidebarPageHeading(title, trailingItems: 0, keepsTitle: true)
                    .padListNavigationChrome(title, displayMode: .inline)
                #endif
            }
        } else {
            content.padListNavigationChrome(title)
        }
    }

    /// On the Mac, a bar attached straight to the page is rebuilt whenever
    /// the results replace the genres or the other way round, so typing
    /// loses the cursor. A stack around the page keeps the field.
    @ViewBuilder
    private func stable(_ content: Content) -> some View {
        #if os(macOS)
        VStack(spacing: 0) { content }
        #else
        content
        #endif
    }
}
