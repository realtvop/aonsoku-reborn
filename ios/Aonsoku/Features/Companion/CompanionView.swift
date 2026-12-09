import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

/// The Companion Server's pages, as the web Discovery page: search across
/// its providers, the runs of its workflows, the music folder's files and
/// the server's settings. Until a server is set up it is only the form that
/// connects one.
struct CompanionView: View {
    // Kept here so switching pages keeps the search and the folder.
    @State private var search = CompanionDiscoverView.Search()
    @State private var folder = CompanionFilesView.Folder()

    @Environment(CompanionStore.self) private var companion
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let page = companion.isConfigured ? router.companionPage : .settings
            Group {
                switch page {
                case .settings:
                    CompanionSettingsView()
                case .discover where companion.isConnected:
                    CompanionDiscoverView(state: $search)
                case .runs where companion.isConnected:
                    CompanionRunsView()
                case .files where companion.isConnected:
                    CompanionFilesView(folder: $folder)
                case .discover, .runs, .files:
                    CompanionUnavailableView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if companion.isConfigured {
                    picker
                        // The band continues the page under it: the settings
                        // form is grouped.
                        .themedBackground(grouped: page == .settings)
                }
            }
            .themedBackground()
            .padListNavigationChrome(t("companion.title"))
            .task {
                if case .failed = companion.status { await companion.refresh() }
            }
        }
    }

    private var picker: some View {
        Picker(t("companion.title"), selection: pageSelection) {
            ForEach(CompanionPage.allCases) { page in
                Text(t("companion.tabs.\(page.rawValue)")).tag(page)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        // Settings is the last segment, so the picker's corner is its own.
        .overlay(alignment: .topTrailing) {
            CompanionUpdateBadge(count: companion.pluginUpdateCount, isSmall: true)
                .alignmentGuide(.top) { $0.height * 0.45 }
                .alignmentGuide(.trailing) { $0.width * 0.6 }
                .allowsHitTesting(false)
        }
        .pageMargins()
        .padding(.vertical, 8)
    }

    private var pageSelection: Binding<CompanionPage> {
        Binding(get: { router.companionPage }, set: { router.companionPage = $0 })
    }
}

// MARK: - Discover

/// Searches the providers on the Companion Server. A result plays a preview
/// through the main player, the results that can play at once as its queue,
/// or starts a download workflow with its link.
struct CompanionDiscoverView: View {
    struct Query: Equatable {
        var text = ""
        var type = CompanionDiscoveryType.track
        var providers: Set<String> = []
    }

    struct Search {
        var draft = ""
        var query = Query()
        /// The query the results on screen answer.
        var searched: Query?
    }

    @Binding var state: Search
    @State private var download: CompanionTriggerRequest?
    @FocusState private var isFieldFocused: Bool

    @Environment(CompanionStore.self) private var companion
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            AppList {
                Section {
                    searchField
                    filters
                    ForEach(providerErrors, id: \.provider) { error in
                        Label(
                            t("companion.discover.providerError", [
                                "provider": providerName(error.provider), "message": error.message,
                            ]),
                            systemImage: "exclamationmark.triangle"
                        )
                        .font(.caption)
                        .themeForeground(.mutedForeground)
                    }
                }
                .listRowSeparator(.hidden)
                .themedRow(plain: true)
                if query.text.isEmpty {
                    if showsDiscoveryStation {
                        CompanionDiscoveryStationCard()
                            .listRowSeparator(.hidden)
                            .themedRow(plain: true)
                    }
                    ForEach(companion.explore.value?.sections ?? [], id: \.rowId) { section in
                        CompanionSectionRows(section: section) {
                            download = CompanionTriggerRequest(discoveryResult: $0)
                        }
                    }
                    if let stations = companion.stations.value?.stations, !stations.isEmpty {
                        CompanionStationsShelf(stations: stations)
                    }
                } else if let results = companion.search.value?.results {
                    let previews = CompanionPreviewList(
                        songs: results.compactMap(\.previewSong), sourceName: query.text
                    )
                    ForEach(results, id: \.rowId) { result in
                        WithPerceptionTracking {
                            CompanionResultRow(result: result, previews: previews) {
                                download = CompanionTriggerRequest(discoveryResult: result)
                            }
                        }
                    }
                    .opacity(companion.search.isLoading ? 0.6 : 1)
                }
            }
            .listStyle(.plain)
            .overlay { states }
            .refreshable {
                if query.text.isEmpty {
                    if hasStations { await companion.loadStations(refresh: true) }
                    if hasFeeds { await companion.loadExplore(refresh: true) }
                } else {
                    await companion.search(query: query.text, type: query.type, providers: Array(query.providers))
                }
            }
            // Clearing the field brings Explore back, from its cache.
            .appOnChange(of: state.draft) {
                if state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { query.text = "" }
            }
            .task(id: query) {
                guard !query.text.isEmpty else {
                    companion.clearSearch()
                    if hasStations { await companion.loadStations() }
                    if hasFeeds { await companion.loadExplore() }
                    return
                }
                guard state.searched != query || companion.search.value == nil else { return }
                state.searched = query
                await companion.search(query: query.text, type: query.type, providers: Array(query.providers))
            }
            .sheet(item: $download) { request in
                CompanionTriggerSheet(request: request)
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            // The full-width search bar's glass capsule, in the list's row.
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.medium))
                    .themeForeground(.mutedForeground)
                TextField(t("companion.discover.placeholder"), text: draft)
                    .textFieldStyle(.plain)
                    .focused($isFieldFocused)
                    .appAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit(submit)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.capsule)
            .onTapGesture { isFieldFocused = true }
            .appInteractiveGlass(in: .capsule)
            Button(t("companion.discover.search"), action: submit)
                .appGlassButtonStyle(prominent: true)
                .disabled(state.draft.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach([CompanionDiscoveryType.track, .album, .playlist], id: \.self) { type in
                    CompanionChip(title: t("companion.discover.type.\(type.rawValue)"), isOn: query.type == type) {
                        query.type = type
                    }
                }
                if searchable.count > 1 {
                    Divider().frame(height: 20)
                    CompanionChip(title: t("companion.discover.allProviders"), isOn: query.providers.isEmpty) {
                        query.providers = []
                    }
                    ForEach(searchable, id: \.id) { provider in
                        CompanionChip(title: provider.rpcName, isOn: query.providers.contains(provider.id)) {
                            if query.providers.contains(provider.id) {
                                query.providers.remove(provider.id)
                            } else {
                                query.providers.insert(provider.id)
                            }
                        }
                        .disabled(provider.status == .unavailable)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var states: some View {
        let search = companion.search
        if query.text.isEmpty {
            let explore = companion.explore
            let noStations = !hasStations || companion.stations.value?.stations.isEmpty == true
            if showsDiscoveryStation {
                EmptyView()
            } else if (!hasFeeds || explore.value?.sections.isEmpty == true) && noStations {
                EmptyStateView(title: t("companion.discover.empty"), systemImage: "magnifyingglass")
            } else if !hasFeeds {
                EmptyView()
            } else if explore.value == nil, let failure = explore.failure {
                ErrorStateView(message: failure.message(t)) {
                    Task { await companion.loadExplore(refresh: true) }
                }
            } else if explore.value == nil {
                LoadingStateView()
            }
        } else if let failure = search.failure {
            ErrorStateView(message: failure.message(t)) {
                Task { await companion.search(query: query.text, type: query.type, providers: Array(query.providers)) }
            }
        } else if search.value == nil {
            LoadingStateView()
        } else if search.value?.results.isEmpty == true {
            EmptyStateView(title: t("companion.discover.noResults"), systemImage: "magnifyingglass")
        }
    }

    private var draft: Binding<String> { $state.draft }
    private var query: Query {
        get { state.query }
        nonmutating set { state.query = newValue }
    }

    private var searchable: [CompanionProvider] {
        companion.capabilities?.providers.filter(\.supportsSearch) ?? []
    }

    /// Whether a provider fills Explore's landing.
    private var hasFeeds: Bool {
        companion.capabilities?.providers.contains { !($0.feeds ?? []).isEmpty } == true
    }

    /// Discovery Station (mixed from the library) shows when a provider
    /// recommends and none lists stations of its own, which may include
    /// its own Discovery Station.
    private var showsDiscoveryStation: Bool {
        let recommends = companion.capabilities?.providers.contains {
            $0.recommend == true && $0.status != .unavailable
        } == true
        guard recommends else { return false }
        guard hasStations else { return true }
        let loads = companion.stations
        return loads.value?.stations.isEmpty ?? (loads.failure != nil)
    }

    private var hasStations: Bool {
        companion.capabilities?.providers.contains { $0.stations == true && $0.status != .unavailable } == true
    }

    private var providerErrors: [CompanionProviderError] {
        query.text.isEmpty
            ? ((companion.explore.value?.providerErrors ?? []) + (companion.stations.value?.providerErrors ?? [])).map {
                CompanionProviderError(provider: $0.provider, message: $0.message)
            }
            : (companion.search.value?.providerErrors ?? []).map {
                CompanionProviderError(provider: $0.provider, message: $0.message)
            }
    }

    private func providerName(_ id: String) -> String {
        companion.capabilities?.providers.first { $0.id == id }?.rpcName ?? id
    }

    private func submit() {
        let text = state.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        query.text = text
    }
}

/// A provider that failed to answer, from a search or Explore.
private struct CompanionProviderError {
    let provider: String
    let message: String
}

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
}

/// A filter that is on or off, as a capsule.
struct CompanionChip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(isOn ? .semibold : .regular))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .foregroundStyle(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.primary))
                .background(
                    isOn ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.1),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A result as a row: its art and names, a preview and a download. A result
/// its provider has a page for opens it.
private struct CompanionResultRow: View {
    let result: CompanionDiscoveryResult
    let previews: CompanionPreviewList
    /// A chart position or track number in front of the row.
    var leading: String?
    var showsArtwork = true
    var showsProvider = true
    let download: () -> Void

    @Environment(CompanionStore.self) private var companion
    @Environment(Router.self) private var router
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let capabilities = companion.capabilities
            let canDownload = capabilities?.canDownload(result) == true
            let artistRoute = capabilities?.artistRoute(for: result)
            HStack(spacing: 12) {
                if let route = capabilities?.route(for: result) {
                    AppNavigationLink(route: route) { info }
                        .buttonStyle(.plain)
                } else {
                    info
                }
                if let song = result.previewSong {
                    CompanionPreviewButton(song: song, list: previews)
                }
                if canDownload {
                    Button(action: download) {
                        Image(systemName: "arrow.down.circle")
                            .font(.title3)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(t("companion.discover.download"))
                }
            }
            .padding(.vertical, 2)
            .contextMenu {
                if canDownload {
                    Button(t("companion.discover.download"), systemImage: "arrow.down.circle", action: download)
                }
                if let artistRoute {
                    Button(t("options.goto.artist"), systemImage: "music.mic") {
                        router.navigate(to: artistRoute)
                    }
                }
                if let link = result.sourceUrl.flatMap(URL.init(string:)) {
                    Link(destination: link) {
                        Label(link.host() ?? link.absoluteString, systemImage: "safari")
                    }
                }
            }
            .themedRow(plain: true)
        }
    }

    private var info: some View {
        HStack(spacing: 12) {
            if let leading {
                Text(leading)
                    .font(.subheadline.monospacedDigit())
                    .themeForeground(.mutedForeground)
                    .frame(minWidth: 24)
            }
            if showsArtwork {
                CompanionArtwork(
                    path: result.artworkUrl, size: 48, symbol: result.symbol, isRound: result.type == .artist
                )
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(result.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .themeForeground(.mutedForeground)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    if showsProvider {
                        Text(companion.capabilities?.providerName(result.provider) ?? result.provider)
                    }
                    if let quality = result.qualityHint { Text(quality) }
                    if let duration = result.durationSec { Text(Formatters.clock(duration)) }
                    if result.inLibrary {
                        Text(t("companion.discover.inLibrary"))
                            .foregroundStyle(.green)
                    }
                }
                .font(.caption)
                .themeForeground(.mutedForeground)
                .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    private var subtitle: String? {
        let parts = [result.artist, result.album].compactMap { $0?.isEmpty == false ? $0 : nil }
        return parts.isEmpty ? result.sourceUrl : parts.joined(separator: " · ")
    }
}

// MARK: - Explore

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

/// A section of Explore or a provider page as rows of a list: its title and
/// See all, then a shelf, a grid, or one row per item (charts numbered).
struct CompanionSectionRows: View {
    let section: CompanionSection
    /// The queue name of its previews; the section's title by default.
    var sourceName: String?
    var showsHeader = true
    var showsMore = true
    /// An album's track list leaves the covers out and numbers its tracks.
    var showsArtwork = true
    let download: (CompanionDiscoveryResult) -> Void

    @Environment(Localizer.self) private var t

    private static let tileWidth: CGFloat = 140

    var body: some View {
        WithPerceptionTracking {
            let previews = CompanionPreviewList(
                songs: section.items.compactMap(\.previewSong), sourceName: sourceName ?? section.title
            )
            let items = Array(section.items.enumerated())
            Section {
                if showsHeader {
                    header
                        .listRowSeparator(.hidden)
                        .themedRow(plain: true)
                }
                switch section.layout {
                case .shelf:
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(items, id: \.offset) { _, item in
                                CompanionTile(result: item, previews: previews, width: Self.tileWidth)
                            }
                        }
                    }
                    .scrollIndicators(.hidden)
                    .listRowSeparator(.hidden)
                    .themedRow(plain: true)
                case .grid:
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: Self.tileWidth), spacing: 12, alignment: .top)],
                        alignment: .leading, spacing: 16
                    ) {
                        ForEach(items, id: \.offset) { _, item in
                            CompanionTile(result: item, previews: previews, width: Self.tileWidth)
                        }
                    }
                    .listRowSeparator(.hidden)
                    .themedRow(plain: true)
                case .list, .chart:
                    ForEach(items, id: \.offset) { index, item in
                        CompanionResultRow(
                            result: item, previews: previews,
                            leading: section.layout == .chart
                                ? "\(index + 1)"
                                : showsArtwork ? nil : item.trackNumber.map { "\($0)" } ?? "",
                            showsArtwork: showsArtwork, showsProvider: false
                        ) {
                            download(item)
                        }
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(alignment: .lastTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(section.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                if let subtitle = section.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .themeForeground(.mutedForeground)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            if showsMore, let more = section.more {
                AppNavigationLink(
                    route: .companionFeed(provider: more.provider, feed: more.feed, cursor: more.cursor)
                ) {
                    Text(t("companion.explore.seeAll"))
                        .font(.subheadline)
                        .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 12)
    }
}

/// A result as a tile, in shelves and grids; artists round and centered.
private struct CompanionTile: View {
    let result: CompanionDiscoveryResult
    let previews: CompanionPreviewList
    let width: CGFloat

    @Environment(CompanionStore.self) private var companion

    var body: some View {
        WithPerceptionTracking {
            Group {
                if let route = companion.capabilities?.route(for: result) {
                    AppNavigationLink(route: route) { content }
                        .buttonStyle(.plain)
                } else {
                    content
                }
            }
            // Outside the link, so it plays rather than opens the page.
            .overlay(alignment: .topTrailing) {
                if let song = result.previewSong {
                    CompanionPreviewButton(song: song, list: previews)
                        .background(.regularMaterial, in: Circle())
                        .padding(6)
                        .offset(y: width - 44)
                }
            }
        }
    }

    private var content: some View {
        VStack(alignment: result.type == .artist ? .center : .leading, spacing: 6) {
            CompanionArtwork(
                path: result.artworkUrl, size: width, symbol: result.symbol, isRound: result.type == .artist
            )
            Text(result.title)
                .font(.tileTitle)
                .lineLimit(1)
            if result.type != .artist, let subtitle {
                Text(subtitle)
                    .font(.tileCaption)
                    .themeForeground(.mutedForeground)
                    .lineLimit(1)
            }
        }
        .frame(width: width, alignment: result.type == .artist ? .center : .leading)
        .contentShape(Rectangle())
    }

    private var subtitle: String? {
        let parts = [result.artist, result.releaseDate.map { String($0.prefix(4)) }]
            .compactMap { $0?.isEmpty == false ? $0 : nil }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// A section's See all: its feed page by page, items of a later page
/// appended to the section with the same id.
struct CompanionFeedView: View {
    let more: CompanionSectionMore

    @State private var sections: [CompanionSection] = []
    @State private var title: String?
    @State private var nextCursor: String?
    @State private var isLoaded = false
    @State private var isLoadingMore = false
    @State private var failure: CompanionFailure?
    @State private var download: CompanionTriggerRequest?

    @Environment(CompanionStore.self) private var companion
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            AppList {
                ForEach(sections, id: \.rowId) { section in
                    CompanionSectionRows(
                        section: section, showsHeader: sections.count > 1, showsMore: false
                    ) {
                        download = CompanionTriggerRequest(discoveryResult: $0)
                    }
                }
                if nextCursor != nil {
                    HStack {
                        Spacer()
                        Button {
                            Task { await loadMore() }
                        } label: {
                            if isLoadingMore {
                                ProgressView().controlSize(.small)
                            } else {
                                Text(t("companion.explore.loadMore"))
                            }
                        }
                        .disabled(isLoadingMore)
                        Spacer()
                    }
                    .listRowSeparator(.hidden)
                    .themedRow(plain: true)
                }
            }
            .listStyle(.plain)
            .overlay {
                if !isLoaded, let failure {
                    ErrorStateView(message: failure.message(t)) { Task { await load() } }
                } else if !isLoaded {
                    LoadingStateView()
                } else if sections.allSatisfy(\.items.isEmpty) {
                    EmptyStateView(title: t("companion.explore.nothing"), systemImage: "music.note.list")
                }
            }
            .refreshable { await load() }
            .task { if !isLoaded { await load() } }
            .themedBackground()
            .padListNavigationChrome(pageTitle)
            .sheet(item: $download) { request in
                CompanionTriggerSheet(request: request)
            }
        }
    }

    private var pageTitle: String {
        if sections.count == 1 { return sections[0].title }
        return title ?? t("companion.explore.feeds.\(more.feed)")
    }

    private func load() async {
        do {
            let page = try await companion.feedPage(more)
            sections = []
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

/// A provider's album, artist or playlist page: its cover, names, year,
/// song count, quality and note, Play and Download, then its sections.
struct CompanionItemView: View {
    let provider: String
    let kind: CompanionLookupKind
    let externalId: String

    @State private var page: CompanionItemPage?
    @State private var failure: CompanionFailure?
    @State private var download: CompanionTriggerRequest?

    @Environment(CompanionStore.self) private var companion
    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            AppList {
                if let page {
                    let tracks = page.sections.first { $0.layout == .list || $0.layout == .chart }
                    Section {
                        header(page.item, tracks: tracks)
                            .listRowSeparator(.hidden)
                            .themedRow(plain: true)
                    }
                    ForEach(page.sections, id: \.rowId) { section in
                        CompanionSectionRows(
                            section: section,
                            sourceName: section.id == tracks?.id ? page.item.title : section.title,
                            showsHeader: !(page.sections.count == 1 && tracks != nil),
                            showsArtwork: page.item.type != .album
                        ) {
                            download = CompanionTriggerRequest(discoveryResult: $0)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if page == nil, let failure {
                    ErrorStateView(message: failure.message(t)) { Task { await load() } }
                } else if page == nil {
                    LoadingStateView()
                }
            }
            .refreshable { await load() }
            .task { if page == nil { await load() } }
            .themedBackground()
            .padListNavigationChrome(page?.item.title ?? "", displayMode: .inline)
            .sheet(item: $download) { request in
                CompanionTriggerSheet(request: request)
            }
        }
    }

    private func header(_ item: CompanionDiscoveryResult, tracks: CompanionSection?) -> some View {
        let previews = CompanionPreviewList(
            songs: tracks?.items.compactMap(\.previewSong) ?? [], sourceName: item.title
        )
        let meta = [
            item.releaseDate.map { String($0.prefix(4)) },
            item.trackCount.map { t("companion.explore.songs", count: Int($0)) },
        ].compactMap { $0 }
        return VStack(alignment: .leading, spacing: 8) {
            CompanionArtwork(path: item.artworkUrl, size: 180, symbol: item.symbol, isRound: item.type == .artist)
                .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
            Text(t("companion.discover.type.\(item.type.rawValue)"))
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .themeForeground(.mutedForeground)
            Text(item.title)
                .font(.title2.weight(.bold))
            if let artist = item.artist {
                if let route = companion.capabilities?.artistRoute(for: item) {
                    AppNavigationLink(route: route) {
                        Text(artist).foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(artist).themeForeground(.mutedForeground)
                }
            }
            if !meta.isEmpty || item.qualityHint != nil {
                HStack(spacing: 6) {
                    if !meta.isEmpty { Text(meta.joined(separator: " · ")) }
                    if let quality = item.qualityHint { Text(quality) }
                }
                .font(.subheadline)
                .themeForeground(.mutedForeground)
            }
            if let note = item.rpcDescription, !note.isEmpty {
                Text(note)
                    .font(.subheadline)
                    .themeForeground(.mutedForeground)
                    .lineLimit(4)
            }
            HStack(spacing: 10) {
                if !previews.songs.isEmpty {
                    Button {
                        player.playCompanionPreviews(previews.songs, startingAt: 0, sourceName: previews.sourceName)
                    } label: {
                        Label(t("companion.explore.play"), systemImage: "play.fill")
                    }
                    .appGlassButtonStyle(prominent: true)
                }
                if companion.capabilities?.canDownload(item) == true {
                    Button {
                        download = CompanionTriggerRequest(discoveryResult: item)
                    } label: {
                        Label(t("companion.discover.download"), systemImage: "arrow.down.circle")
                    }
                    .appGlassButtonStyle(prominent: false)
                }
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 8)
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

// MARK: - Stations

/// Starts a station and reports why it could not.
@MainActor
private func startStation(
    _ station: CompanionStationStore, toasts: ToastCenter, t: Localizer,
    _ start: @escaping @MainActor (CompanionStationStore) async throws -> Void
) {
    Task {
        do {
            try await start(station)
        } catch CompanionStationStore.StartError.nothingToPlay {
            toasts.show(.key("companion.explore.discoveryStation.nothing"))
        } catch {
            let message = (error as? CompanionFailure)?.message(t) ?? error.localizedDescription
            toasts.show(.key("companion.explore.stationFailed", ["message": message]), style: .error)
        }
    }
}

/// Explore's first row when a provider recommends: starts Discovery
/// Station from the favourite songs and the one playing.
private struct CompanionDiscoveryStationCard: View {
    @Environment(CompanionStationStore.self) private var station
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let title = t("companion.explore.discoveryStation.title")
            HStack(spacing: 14) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(Color.accentColor, in: Circle())
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.headline)
                    Text(t("companion.explore.discoveryStation.description"))
                        .font(.subheadline)
                        .themeForeground(.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button {
                    startStation(station, toasts: toasts, t: t) { try await $0.startDiscovery(name: title) }
                } label: {
                    if station.isStarting {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(t("companion.explore.discoveryStation.start"), systemImage: "play.fill")
                    }
                }
                .appGlassButtonStyle(prominent: true)
                .disabled(station.isStarting)
            }
            .padding(16)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
            .padding(.top, 8)
        }
    }
}

/// The providers' stations as a sideways shelf; a tile plays its station.
private struct CompanionStationsShelf: View {
    let stations: [CompanionDiscoveryResult]

    @Environment(CompanionStationStore.self) private var station
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Section {
                Text(t("companion.explore.stations"))
                    .font(.title3.weight(.semibold))
                    .padding(.top, 12)
                    .listRowSeparator(.hidden)
                    .themedRow(plain: true)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(stations, id: \.rowId) { item in
                            Button {
                                let ref = CompanionStationRef(externalId: item.externalId, provider: item.provider)
                                startStation(station, toasts: toasts, t: t) {
                                    try await $0.start(.station(ref), name: item.title)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    CompanionArtwork(path: item.artworkUrl, size: 140, symbol: "dot.radiowaves.left.and.right")
                                        .overlay(alignment: .bottomTrailing) {
                                            Image(systemName: "play.fill")
                                                .frame(width: 32, height: 32)
                                                .background(.regularMaterial, in: Circle())
                                                .padding(6)
                                        }
                                    Text(item.title)
                                        .font(.tileTitle)
                                        .lineLimit(1)
                                }
                                .frame(width: 140, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(station.isStarting)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .listRowSeparator(.hidden)
                .themedRow(plain: true)
            }
        }
    }
}
