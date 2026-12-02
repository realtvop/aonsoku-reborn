import AonsokuKit
import Perception
import SwiftUI

/// An album with a compact cover over the artwork color band, native title and
/// artist information, and the shared Liquid Glass playback action row.
struct AlbumDetailView: View {
    let albumId: String
    /// What the link already knew, shown while the album loads.
    var preview: Album?

    @State private var detail: AlbumDetail?
    @State private var phase = LoadPhase.idle
    @State private var loadedRevision: Int?
    @State private var comment: AttributedString?
    @State private var extras: Extras?
    @State private var palette: ArtworkPalette?
    @State private var headerHeight: CGFloat = 360
    @State private var selection = Set<SongRowTag>()

    @Environment(AppModel.self) private var app
    @Environment(LibrarySyncStore.self) private var sync
    @Environment(NetworkMonitor.self) private var network
    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t
    @Environment(\.themeContext) private var theme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.locale) private var locale

    /// What loads after the tracks.
    private struct Extras {
        var notes: AttributedString?
        var lastFmUrl: URL?
        var moreByArtist: ArtistShelf?
        var moreInGenre: GenreShelf?
    }

    private struct ArtistShelf {
        let artist: Artist
        let albums: [Album]
    }

    private struct GenreShelf {
        let genre: String
        let albums: [Album]
    }

    private var album: Album? {
        detail?.album ?? preview
    }

    private var songs: [Song] {
        detail?.songs ?? []
    }

    var body: some View {
        WithPerceptionTracking {
            AppList(selection: $selection) {
                if let album {
                    VStack(alignment: .leading, spacing: 0) {
                        header(album)
                            .environment(\.colorScheme, theme.palette.isDark ? .dark : .light)
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.size.height
                            } action: { height in
                                headerHeight = height
                            }
                        if sizeClass != .regular {
                            playButtons(album)
                                .pageMargins()
                                .padding(.top, 16)
                        }
                        if let notes = extras?.notes {
                            AboutCard(
                                title: t("album.info.about", ["name": album.name]),
                                text: notes,
                                links: extras?.lastFmUrl.map {
                                    [AboutLink(title: t("album.info.lastfm"), url: $0)]
                                } ?? []
                            )
                            .pageMargins()
                            #if !os(macOS)
                            .padding(.top, 24)
                            #endif
                        }
                    }
                    #if os(macOS)
                    .padding(.bottom, extras?.notes == nil ? 0 : 20)
                    #else
                    .padding(.bottom, 20)
                    #endif
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)

                    tracks(album)

                    VStack(alignment: .leading, spacing: 0) {
                        if detail != nil {
                            footer(album)
                                .padding(.top, 20)
                        }
                        if let shelf = extras?.moreByArtist {
                            artistShelf(shelf)
                                .padding(.top, Layout.sectionSpacing)
                        }
                        if let shelf = extras?.moreInGenre {
                            genreShelf(shelf)
                                .padding(.top, Layout.sectionSpacing)
                        }
                    }
                    .padding(.bottom, 24)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            }
            .appSelectableListStyle()
            .environment(\.defaultMinListRowHeight, 0)
            .appSelectionMenu(forSelectionType: SongRowTag.self) { tags in
                SongSelectionMenuItems(songs: selectedSongs(tags), context: .album) { playFirst(of: tags) }
            } primaryAction: { tags in
                playFirst(of: tags)
            }
            .overlay {
                WithPerceptionTracking {
                    if album == nil {
                        if case let .failed(message) = phase {
                            ErrorStateView(message: message) {
                                Task { await refreshIfNeeded() }
                            }
                        } else {
                            LoadingStateView()
                        }
                    }
                }
            }
            .artworkPalette(album?.coverArt, into: $palette)
            .detailBand(palette, headerHeight: headerHeight)
            .themedBackground()
            .padPageTitle(album?.name)
            .scrollRevealedTitle(
                album?.name ?? "",
                threshold: sizeClass == .regular ? 220 : 330,
                headerIsDark: theme.palette.isDark
            )
            #if os(iOS)
            .modifier(AlbumBackButton(openedFromArtwork: preview != nil))
            #endif
            .appPageToolbar {
                ToolbarItem(placement: .appTrailing) {
                    WithPerceptionTracking {
                        Menu {
                            if let album {
                                AlbumMenuItems(album: album)
                            }
                        } label: {
                            Label(
                                t("playlist.buttons.options", ["name": album?.name ?? ""]),
                                systemImage: "ellipsis"
                            )
                        }
                        .disabled(album == nil)
                    }
                }
            }
            .offlineBanner()
            .task(id: sync.revision) {
                await refreshIfNeeded()
            }
            .refreshable {
                if await load() {
                    await loadExtras()
                }
            }
        }
    }

    // MARK: - Header

    @ViewBuilder
    private func header(_ album: Album) -> some View {
        #if os(macOS)
        MacArtworkDetailHeader {
            cover(album)
        } details: {
            VStack(alignment: .leading, spacing: 4) {
                titles(album, font: .title.bold())
            }
        } actions: {
            playButtons(album)
        }
        #else
        if sizeClass == .regular {
            HStack(alignment: .bottom, spacing: 28) {
                cover(album)
                    .frame(width: 220, height: 220)
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 4) {
                        titles(album, font: .title.bold())
                    }
                    playButtons(album)
                }
                .frame(maxWidth: .infinity, minHeight: 220, alignment: .bottomLeading)
            }
            .pageMargins()
            .padding(.top, 12)
        } else {
            VStack(spacing: 0) {
                cover(album)
                    .frame(width: 200, height: 200)
                    .padding(.horizontal, 24)
                VStack(spacing: 4) {
                    titles(album, font: .title2.bold())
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

    private func cover(_ album: Album) -> some View {
        ArtworkImage(id: album.coverArt, size: .large, cornerRadius: 10)
            .detailZoomDestination(.album(albumId), cornerRadius: 10)
            #if !os(macOS)
            .shadow(color: .black.opacity(0.22), radius: 20, y: 10)
            #endif
    }

    @ViewBuilder
    private func titles(_ album: Album, font: Font) -> some View {
        Text(album.name)
            .font(font)
            .foregroundStyle(Color.primary)
            .lineLimit(3)
            .accessibilityAddTraits(.isHeader)
        artistLink(album)
            .font(.title3)
            .lineLimit(2)
        details(album)
            .padding(.top, 2)
    }

    /// Explicit buttons keep List from adding a disclosure accessory to
    /// the entire header row when only the artist should navigate.
    @ViewBuilder
    private func artistLink(_ album: Album) -> some View {
        let credits = album.creditedArtists.filter { $0.id?.isEmpty == false }
        if credits.count > 1 {
            Menu {
                ForEach(credits, id: \.self) { credit in
                    WithPerceptionTracking {
                        Button(credit.name) {
                            router.navigate(to: .artist(id: credit.id ?? "", name: credit.name))
                        }
                    }
                }
            } label: {
                Text(album.artistLine)
                    .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .menuIndicator(.hidden)
            .foregroundStyle(.tint)
        } else if let credit = credits.first, let id = credit.id {
            Button {
                router.navigate(to: .artist(id: id, name: credit.name))
            } label: {
                Text(album.artistLine)
                    .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .foregroundStyle(.tint)
        } else {
            Text(album.artistLine)
                .foregroundStyle(Color.primary.opacity(0.8))
        }
    }

    private func details(_ album: Album) -> some View {
        HStack(spacing: 5) {
            if let genre = album.primaryGenre {
                Button {
                    router.navigate(to: .albums(AlbumListQuery(filter: .byGenre(genre))))
                } label: {
                    Text(genre.uppercased(with: locale))
                        .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
            }
            if let year = album.year, year > 0 {
                if album.primaryGenre != nil {
                    Text(verbatim: "·")
                }
                Text(verbatim: String(year))
            }
            if album.explicitStatus == .explicit {
                ExplicitBadge(style: AnyShapeStyle(Color.primary.opacity(0.8)))
            }
            AlbumCacheBadge(albumId: album.id, style: AnyShapeStyle(Color.primary.opacity(0.8)))
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(Color.primary.opacity(0.8))
        .lineLimit(1)
    }

    private func playButtons(_ album: Album) -> some View {
        PlayShuffleButtons(
            canShuffle: songs.count > 1,
            alignment: sizeClass == .regular ? .leading : .center
        ) {
            play(album, shuffle: false)
        } shuffle: {
            play(album, shuffle: true)
        } trailing: {
            FavoriteActionButton(kind: .album, id: album.id)
        }
        .disabled(songs.isEmpty)
    }

    private func selectedSongs(_ tags: Set<SongRowTag>) -> [Song] {
        tags.map(\.position).sorted().compactMap { songs.indices.contains($0) ? songs[$0] : nil }
    }

    private func playFirst(of tags: Set<SongRowTag>) {
        guard let album, let first = tags.map(\.position).min() else { return }
        play(album, startingAt: first, shuffle: false)
    }

    private func play(_ album: Album, startingAt index: Int? = nil, shuffle: Bool) {
        guard !songs.isEmpty else { return }
        player.play(
            songs,
            startingAt: index,
            shuffle: shuffle,
            source: .album(album.id),
            sourceName: album.name
        )
    }

    // MARK: - Tracks

    @ViewBuilder
    private func tracks(_ album: Album) -> some View {
        if !songs.isEmpty {
            let discs = Disc.groups(of: songs, titles: album.discTitles)
            let numbersTracks = songs.contains { ($0.track ?? 0) > 0 }
            ForEach(discs) { disc in
                WithPerceptionTracking {
                    if discs.count > 1 {
                        discHeader(disc)
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                    ForEach(disc.tracks) { track in
                        WithPerceptionTracking {
                            let tag = SongRowTag(position: track.index)
                            SongRow(
                                song: track.song,
                                leading: .number(numbersTracks ? track.song.track : track.index + 1),
                                subtitle: track.song.artistLine == album.artistLine ? .none : .artist,
                                context: .album,
                                isFirst: track.index == 0,
                                isLast: track.index == songs.count - 1,
                                isSelected: selection.contains(tag)
                            ) {
                                play(album, startingAt: track.index, shuffle: false)
                            }
                            .listRowBackground(Color.clear)
                            .tag(tag)
                        }
                    }
                }
            }
        } else {
            Group {
                if detail == nil {
                    if case let .failed(message) = phase {
                        ErrorStateView(message: message) {
                            Task { await refreshIfNeeded() }
                        }
                        .frame(minHeight: 220)
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    }
                } else if album.songCount > 0, !network.isOnline {
                    EmptyStateView(
                        title: t("album.detail.songsUnavailableTitle"),
                        systemImage: "icloud.slash",
                        description: t("album.detail.songsUnavailable")
                    )
                    .frame(minHeight: 220)
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
    }

    /// The web's disc divider: a disc symbol and "Disc 2 · Title".
    private func discHeader(_ disc: Disc) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "opticaldisc")
                .frame(width: 26)
                .accessibilityHidden(true)
            Text(t("album.table.discNumber", ["number": String(disc.number)]))
            if let title = disc.title {
                Text(verbatim: "·")
                Text(title)
                    .lineLimit(1)
            }
        }
        .font(.subheadline.weight(.medium))
        .themeForeground(.mutedForeground)
        .padding(.top, disc.id == 0 ? 0 : 22)
        .padding(.bottom, 4)
        .pageMargins()
        .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Footer

    /// The release date, length, the first track's comment and the labels,
    /// in small print under the tracks.
    private func footer(_ album: Album) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let released = releaseDate(album) {
                Text(released)
            }
            Text(
                "\(t("playlist.songCount", count: max(album.songCount, songs.count))), \(Formatters.totalDuration(album.duration, locale: locale))"
            )
            if let comment {
                Text(comment)
                    .textSelection(.enabled)
                    .padding(.top, 10)
            }
            let labels = recordLabelLines(album)
            if !labels.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(labels, id: \.self) { line in
                        WithPerceptionTracking {
                            Text(line)
                        }
                    }
                }
                .padding(.top, 10)
            }
        }
        .font(.footnote)
        .themeForeground(.mutedForeground)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pageMargins()
    }

    private func releaseDate(_ album: Album) -> String? {
        let date = album.releaseDate ?? album.originalReleaseDate ?? ItemDate(year: album.year)
        return Formatters.releaseDate(date, locale: locale)
    }

    /// "℗ 2021 Label" for up to three labels.
    private func recordLabelLines(_ album: Album) -> [String] {
        var seen = Set<String>()
        let year = album.year.flatMap { $0 > 0 ? "\($0) " : nil } ?? ""
        return album.recordLabels
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .prefix(3)
            .map { "℗ \(year)\($0)" }
    }

    // MARK: - Artist recommendations

    private func artistShelf(_ shelf: ArtistShelf) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                router.navigate(to: .artist(id: shelf.artist.id, name: shelf.artist.name))
            } label: {
                TitleDisclosureLabel {
                    Text(t("native.album.moreFromArtist", ["name": shelf.artist.name]))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                }
                .displayFont(.section)
                .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.touchFeedback)
            .hoverEffect(.highlight)
            .accessibilityAddTraits(.isHeader)
            .pageMargins()

            AlbumShelf(albums: shelf.albums, caption: .year)
        }
    }

    private func genreShelf(_ shelf: GenreShelf) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                router.navigate(to: .albums(AlbumListQuery(filter: .byGenre(shelf.genre))))
            } label: {
                TitleDisclosureLabel {
                    Text(t("album.more.genreTitle", ["genre": shelf.genre]))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                }
                .displayFont(.section)
                .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.touchFeedback)
            .hoverEffect(.highlight)
            .accessibilityAddTraits(.isHeader)
            .pageMargins()

            AlbumShelf(albums: shelf.albums, caption: .year)
        }
    }

    // MARK: - Loading

    /// Loads once per library revision, so returning to the page does not
    /// reload it but a finished sync does.
    private func refreshIfNeeded() async {
        let revision = sync.revision
        guard loadedRevision != revision else { return }
        guard await load() else { return }
        loadedRevision = revision
        if extras == nil {
            await loadExtras()
        }
    }

    /// Shows the local copy at once, then the server's. Returns whether the
    /// page has an album to show.
    private func load() async -> Bool {
        let repository = app.repository
        if detail == nil, let cached = await repository.cachedAlbum(id: albumId) {
            show(cached)
        }
        if detail == nil {
            phase = .loading
        }
        do {
            let loaded = try await repository.album(id: albumId)
            guard !Task.isCancelled else { return false }
            show(loaded)
            phase = .loaded
            return true
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return false }
            guard detail != nil else {
                phase = .failed(network.isOnline ? error.localizedDescription : t("offline.disconnected"))
                return false
            }
            // The local copy stays.
            phase = .loaded
            return true
        }
    }

    private func show(_ loaded: AlbumDetail) {
        detail = loaded
        let text = loaded.songs.first?.comment?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        comment = text.isEmpty ? nil : RichText.linkified(text)
    }

    private func loadExtras() async {
        guard let album else { return }
        let repository = app.repository
        let id = album.id
        async let info = repository.albumInfo(id: id)
        async let byArtist = Self.loadArtistShelf(artistId: album.artistId, excluding: id, in: repository)
        async let byGenre = Self.loadGenreShelf(genre: album.primaryGenre, excluding: id, in: repository)
        let (loadedInfo, artistShelf, genreShelf) = await (info, byArtist, byGenre)
        guard !Task.isCancelled else { return }
        let notes = loadedInfo?.notes.map { RichText.html($0) }
        extras = Extras(
            notes: notes.flatMap { $0.characters.isEmpty ? nil : $0 },
            lastFmUrl: loadedInfo?.lastFmUrl.flatMap { Self.webURL($0) },
            moreByArtist: artistShelf,
            moreInGenre: genreShelf
        )
    }

    /// The artist's other albums, newest first.
    private static func loadArtistShelf(
        artistId: String?,
        excluding id: String,
        in repository: LibraryRepository
    ) async -> ArtistShelf? {
        guard let artistId, !artistId.isEmpty,
              let artist = try? await repository.artist(id: artistId)
        else { return nil }
        let albums = Array(artist.albums.filter { $0.id != id }.prefix(16))
        guard !albums.isEmpty else { return nil }
        return ArtistShelf(artist: artist.artist, albums: albums)
    }

    /// Other albums of the album's first genre, in the library's name order.
    private static func loadGenreShelf(
        genre: String?,
        excluding id: String,
        in repository: LibraryRepository
    ) async -> GenreShelf? {
        guard let genre, !genre.isEmpty,
              let page = try? await repository.albums(AlbumListQuery(filter: .byGenre(genre)), offset: 0, limit: 17)
        else { return nil }
        let albums = Array(page.items.filter { $0.id != id }.prefix(16))
        guard !albums.isEmpty else { return nil }
        return GenreShelf(genre: genre, albums: albums)
    }

    static func webURL(_ string: String) -> URL? {
        guard let url = URL(string: string.trimmingCharacters(in: .whitespaces)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }
}

#if os(iOS)
private struct AlbumBackButton: ViewModifier {
    /// Artwork links supply a preview. Menu routes use the standard back gesture.
    let openedFromArtwork: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(Localizer.self) private var t

    func body(content: Content) -> some View {
        if #available(iOS 26, *), openedFromArtwork {
            content
                .navigationBarBackButtonHidden()
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.backward")
                                .font(.system(size: 17, weight: .semibold))
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .appGlass(in: Circle(), interactive: true)
                        .accessibilityLabel(t("navigation.back"))
                    }
                    // Keep the glass out of the navigation bar's item-matching animation.
                    .sharedBackgroundVisibility(.hidden)
                }
        } else {
            content
        }
    }
}
#endif

/// The tracks on one disc.
private struct Disc: Identifiable {
    struct Track: Identifiable {
        /// Position in the whole album, for playback.
        let index: Int
        let song: Song

        var id: Int { index }
    }

    /// Position among the album's discs.
    let id: Int
    let number: Int
    let title: String?
    var tracks: [Track]

    /// Consecutive songs on the same disc, in album order.
    static func groups(of songs: [Song], titles: [DiscTitle]) -> [Disc] {
        var discs: [Disc] = []
        for (index, song) in songs.enumerated() {
            let number = song.discNumber ?? 1
            let track = Track(index: index, song: song)
            if discs.last?.number == number {
                discs[discs.count - 1].tracks.append(track)
            } else {
                let title = titles.first { $0.disc == number }?.title
                discs.append(Disc(
                    id: discs.count,
                    number: number,
                    title: title.flatMap { $0.isEmpty ? nil : $0 },
                    tracks: [track]
                ))
            }
        }
        return discs
    }
}

extension Album {
    /// The genre to show and link to.
    var primaryGenre: String? {
        let genre = genre ?? genres.first
        guard let genre, !genre.isEmpty else { return nil }
        return genre
    }
}
