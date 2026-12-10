import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

/// Browse and search across the providers on the Companion Server. The
/// landing shows what they suggest, section by section, and their stations.
/// Return in the search field searches, for the kind chosen under it, and
/// clearing the field brings the landing back from its cache. The toolbar
/// narrows both to some providers.
struct CompanionDiscoverView: View {
    struct Query: Equatable {
        var text = ""
        var type = CompanionDiscoveryType.track
        /// The providers asked; all of them while empty.
        var providers: Set<String> = []
    }

    struct Search {
        var draft = ""
        var query = Query()
        /// The query the results on screen answer.
        var searched: Query?
    }

    @Binding var state: Search
    @State private var showsProviderErrors = false

    @Environment(CompanionStore.self) private var companion
    @Environment(Localizer.self) private var t

    private static let types: [CompanionDiscoveryType] = [.track, .album, .playlist]

    var body: some View {
        WithPerceptionTracking {
            Group {
                if query.text.isEmpty {
                    landing
                } else {
                    results
                }
            }
            .padSidebarPageHeading(t("companion.title"), trailingItems: filter == nil ? 1 : 2, keepsTitle: true)
            .overlay { states }
            .appRefreshable { await refresh() }
            // Clearing the field brings the landing back, from its cache.
            .appOnChange(of: state.draft) {
                if state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { query.text = "" }
            }
            .task(id: query) { await load() }
            .companionDownloads()
            .themedBackground()
            .companionPagesToolbar(filter: filter)
            .appFilterField(text: $state.draft, prompt: t("companion.discover.placeholder"), onSubmit: submit)
        }
    }

    // MARK: - Landing

    private var landing: some View {
        AppPageScroll {
            LazyVStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                if hasControls {
                    controls
                }
                if hasFeeds, companion.explore.value == nil, companion.explore.failure == nil {
                    CompanionSkeleton(kind: .shelves(3))
                }
                ForEach(sections, id: \.rowId) { section in
                    WithPerceptionTracking {
                        CompanionSectionView(section: section)
                    }
                }
                if !stations.isEmpty {
                    CompanionStationsSection(stations: stations)
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }

    /// The explore sections of the providers chosen.
    private var sections: [CompanionSection] {
        let sections = companion.explore.value?.sections ?? []
        guard !query.providers.isEmpty else { return sections }
        return sections.filter { query.providers.contains($0.provider) }
    }

    private var stations: [CompanionDiscoveryResult] {
        let stations = companion.stations.value?.stations ?? []
        guard !query.providers.isEmpty else { return stations }
        return stations.filter { query.providers.contains($0.provider) }
    }

    // MARK: - Results

    private var results: some View {
        AppList {
            if hasControls {
                controls
                    .companionListBlock()
            }
            if let results = companion.search.value?.results {
                resultRows(results)
                    .opacity(companion.search.isLoading ? 0.6 : 1)
            } else if companion.search.failure == nil {
                CompanionSkeleton(kind: .rows(8))
                    .companionListBlock()
            }
        }
        .appPlainListStyle()
    }

    /// Songs as rows and the rest as tiles; results of several kinds start
    /// with the first as a card, then the songs, then a shelf per kind.
    @ViewBuilder
    private func resultRows(_ results: [CompanionDiscoveryResult]) -> some View {
        let previews = CompanionPreviewList(songs: results.compactMap(\.previewSong), sourceName: query.text)
        let entries = results.entries
        let kinds = Self.kinds(of: results)
        let showsProvider = query.providers.count != 1 && searchable.count > 1
        if kinds.count > 1, let top = entries.first {
            CompanionTopResultCard(result: top.result, previews: previews)
                .pageMargins()
                .companionListBlock()
            let tracks = entries.dropFirst().filter { $0.result.type == .track }
            if !tracks.isEmpty {
                CompanionSectionHeader(title: t("companion.discover.type.track"))
                    .pageMargins()
                    .companionListBlock(top: 16, bottom: 4)
                ForEach(tracks) { entry in
                    WithPerceptionTracking {
                        CompanionResultRow(
                            result: entry.result, previews: previews, showsProvider: showsProvider, isListRow: true
                        )
                    }
                }
            }
            ForEach(kinds.filter { $0 != .track }, id: \.self) { kind in
                WithPerceptionTracking {
                    let items = entries.dropFirst().filter { $0.result.type == kind }
                    if !items.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            CompanionSectionHeader(title: t("companion.discover.type.\(kind.rawValue)"))
                                .pageMargins()
                            CompanionShelf(entries: Array(items), previews: previews)
                        }
                        .companionListBlock(top: 16)
                    }
                }
            }
        } else if kinds.first == .track {
            ForEach(entries) { entry in
                WithPerceptionTracking {
                    CompanionResultRow(
                        result: entry.result, previews: previews, showsProvider: showsProvider, isListRow: true
                    )
                }
            }
        } else if !entries.isEmpty {
            CompanionTileGrid(entries: entries, previews: previews)
                .padding(.vertical, 8)
                .companionListBlock()
        }
    }

    /// The kinds of results, in the order they first come.
    private static func kinds(of results: [CompanionDiscoveryResult]) -> [CompanionItemType] {
        var kinds: [CompanionItemType] = []
        for result in results where !kinds.contains(result.type) {
            kinds.append(result.type)
        }
        return kinds
    }

    // MARK: - Controls

    private var hasControls: Bool {
        isSearching || !providerErrors.isEmpty
    }

    /// The kind to search for, while searching, and the providers that
    /// failed to answer.
    private var controls: some View {
        let errors = providerErrors
        return VStack(alignment: .leading, spacing: 10) {
            if isSearching {
                scope
            }
            if !errors.isEmpty {
                CompanionProviderNotice(errors: errors, isExpanded: $showsProviderErrors)
            }
        }
    }

    private var scope: some View {
        Picker(t("companion.discover.search"), selection: $state.query.type) {
            ForEach(Self.types, id: \.self) { type in
                Text(t("companion.discover.type.\(type.rawValue)")).tag(type)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 360, alignment: .leading)
        .pageMargins()
    }

    // MARK: - States

    @ViewBuilder
    private var states: some View {
        if query.text.isEmpty {
            let explore = companion.explore
            let noStations = !hasStations || companion.stations.value?.stations.isEmpty == true
            if (!hasFeeds || explore.value?.sections.isEmpty == true) && noStations {
                EmptyStateView(title: t("companion.discover.empty"), systemImage: "magnifyingglass")
            } else if hasFeeds, explore.value == nil, let failure = explore.failure, stations.isEmpty {
                ErrorStateView(message: failure.message(t)) {
                    Task { await companion.loadExplore(refresh: true) }
                }
            } else if !query.providers.isEmpty, explore.value != nil, sections.isEmpty, stations.isEmpty {
                EmptyStateView(title: t("companion.explore.nothing"), systemImage: "line.3.horizontal.decrease.circle")
            }
        } else if let failure = companion.search.failure {
            ErrorStateView(message: failure.message(t)) {
                Task { await search() }
            }
        } else if companion.search.value?.results.isEmpty == true, !companion.search.isLoading {
            EmptyStateView(title: t("companion.discover.noResults"), systemImage: "magnifyingglass")
        }
    }

    // MARK: - Loading

    private func load() async {
        guard !query.text.isEmpty else {
            companion.clearSearch()
            if hasStations { await companion.loadStations() }
            if hasFeeds { await companion.loadExplore() }
            return
        }
        guard state.searched != query || companion.search.value == nil else { return }
        state.searched = query
        await search()
    }

    private func refresh() async {
        if query.text.isEmpty {
            if hasStations { await companion.loadStations(refresh: true) }
            if hasFeeds { await companion.loadExplore(refresh: true) }
        } else {
            await search()
        }
    }

    /// Searches the providers chosen that search; those that only suggest
    /// or play stations are left out unless nothing else is chosen.
    private func search() async {
        let searching = query.providers.filter { id in searchable.contains { $0.id == id } }
        let providers = searching.isEmpty ? query.providers : searching
        await companion.search(query: query.text, type: query.type, providers: Array(providers))
    }

    /// Return searches; again for the same words, it searches afresh.
    private func submit() {
        let text = state.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if text == query.text {
            state.searched = query
            Task { await search() }
        } else {
            query.text = text
        }
    }

    // MARK: - Model

    private var query: Query {
        get { state.query }
        nonmutating set { state.query = newValue }
    }

    private var isSearching: Bool {
        !query.text.isEmpty || !state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchable: [CompanionProvider] {
        companion.capabilities?.providers.filter(\.supportsSearch) ?? []
    }

    /// Whether a provider fills the landing.
    private var hasFeeds: Bool {
        companion.capabilities?.providers.contains { !($0.feeds ?? []).isEmpty } == true
    }

    private var hasStations: Bool {
        companion.capabilities?.providers.contains { $0.stations == true && $0.status != .unavailable } == true
    }

    /// The providers to choose from: those that search, suggest or play
    /// stations, while there is more than one.
    private var filter: CompanionProviderFilter? {
        let providers = companion.capabilities?.providers.filter {
            $0.supportsSearch || !($0.feeds ?? []).isEmpty || $0.stations == true
        } ?? []
        guard providers.count > 1 else { return nil }
        return CompanionProviderFilter(providers: providers, selection: $state.query.providers)
    }

    private var providerErrors: [CompanionProviderError] {
        let errors = query.text.isEmpty
            ? (companion.explore.value?.providerErrors ?? []) + (companion.stations.value?.providerErrors ?? [])
            : companion.search.value?.providerErrors ?? []
        var seen = Set<String>()
        return errors.compactMap { error in
            guard seen.insert(error.provider).inserted else { return nil }
            return CompanionProviderError(
                provider: error.provider,
                name: companion.capabilities?.providerName(error.provider) ?? error.provider,
                message: error.message
            )
        }
    }
}

/// A provider that failed to answer, from a search or the landing.
struct CompanionProviderError: Identifiable {
    let provider: String
    let name: String
    let message: String

    var id: String { provider }
}

/// The providers that failed to answer, by name in one capsule; a tap shows
/// what each said.
private struct CompanionProviderNotice: View {
    let errors: [CompanionProviderError]
    @Binding var isExpanded: Bool

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.smooth(duration: 0.25)) { isExpanded.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(errors.map(\.name).joined(separator: ", "))
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .imageScale(.small)
                            .themeForeground(.mutedForeground)
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    }
                    .font(.footnote.weight(.medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .themeBackground(.muted, in: Capsule())
                    .frame(minHeight: AppMetrics.rowHeight)
                    .contentShape(.rect)
                }
                .buttonStyle(.touchFeedback)
                .accessibilityValue(isExpanded ? "" : errors.map(\.message).joined(separator: "; "))
                if isExpanded {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(errors) { error in
                            Text(t("companion.discover.providerError", [
                                "provider": error.name, "message": error.message,
                            ]))
                            .font(.footnote)
                            .themeForeground(.mutedForeground)
                            .textSelection(.enabled)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .pageMargins()
        }
    }
}

extension View {
    /// A full-width block in a `List` that is not a row of its own: no
    /// insets at the sides, no separators, the page behind it.
    func companionListBlock(top: CGFloat = 8, bottom: CGFloat = 8) -> some View {
        listRowInsets(EdgeInsets(top: top, leading: 0, bottom: bottom, trailing: 0))
            .listRowSeparator(.hidden)
            .themedRow(plain: true)
    }
}
