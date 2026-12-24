import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

/// Browse and search across the providers on the Companion Server. The
/// landing shows what they suggest and their stations, one tab at a time,
/// each provider's part together.
/// Return in the search field searches, for the kind chosen under it, and
/// clearing the field brings the landing back from its cache. The toolbar
/// narrows both to some providers. The tab and those providers are kept.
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
    /// The tabs' groups that show all their sections.
    @State private var expanded: Set<String> = []
    @AppStorage("companion.explore.tab.v1") private var savedTab = CompanionExploreTab.forYou
    /// The providers chosen, separated by spaces.
    @AppStorage("companion.explore.providers.v1") private var savedProviders = ""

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
            .appOnChange(of: query.providers) { savedProviders = query.providers.sorted().joined(separator: " ") }
            .onAppear {
                if query.providers.isEmpty, !savedProviders.isEmpty {
                    query.providers = Set(savedProviders.split(separator: " ").map(String.init))
                }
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
                if isLandingLoading {
                    CompanionSkeleton(kind: .shelves(3))
                }
                ForEach(groups) { group in
                    if showsProviderHeadings {
                        WithPerceptionTracking {
                            CompanionProviderHeading(
                                provider: group.provider,
                                name: companion.capabilities?.providerName(group.provider) ?? group.provider
                            )
                        }
                    }
                    ForEach(shownSections(of: group), id: \.rowId) { section in
                        WithPerceptionTracking {
                            CompanionSectionView(section: section)
                        }
                    }
                    if shownSections(of: group).count < group.sections.count {
                        WithPerceptionTracking {
                            Button(t("generic.seeMore")) { expanded.insert(expansionKey(group)) }
                                .buttonStyle(.bordered)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    if !group.stations.isEmpty {
                        CompanionStationGrid(stations: group.stations)
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }

    private var groups: [CompanionExploreGroup] {
        CompanionExploreGroup.groups(
            of: tab,
            sections: companion.explore.value?.sections ?? [],
            stations: companion.stations.value?.stations ?? [],
            providers: landingProviders
        )
    }

    private func shownSections(of group: CompanionExploreGroup) -> [CompanionSection] {
        expanded.contains(expansionKey(group))
            ? group.sections
            : Array(group.sections.prefix(CompanionExploreGroup.sectionLimit))
    }

    private func expansionKey(_ group: CompanionExploreGroup) -> String {
        "\(tab.rawValue):\(group.provider)"
    }

    /// The tabs a provider can fill.
    private var tabs: [CompanionExploreTab] {
        let providers = companion.capabilities?.providers ?? []
        return CompanionExploreTab.allCases.filter { tab in providers.contains { tab.isFilled(by: $0) } }
    }

    private var tab: CompanionExploreTab {
        let tabs = tabs
        return tabs.contains(savedTab) ? savedTab : tabs.first ?? .forYou
    }

    /// The providers that can fill the tab.
    private var tabProviders: Set<String> {
        let tab = tab
        return Set((companion.capabilities?.providers ?? []).filter { tab.isFilled(by: $0) }.map(\.id))
    }

    /// Those of them chosen; all, as an empty set, when none is.
    private var landingProviders: Set<String> {
        query.providers.intersection(tabProviders)
    }

    private var showsProviderHeadings: Bool {
        (landingProviders.isEmpty ? tabProviders : landingProviders).count > 1
    }

    private var isLandingLoading: Bool {
        guard !tabs.isEmpty else { return false }
        return tab == .stations
            ? companion.stations.value == nil && companion.stations.failure == nil
            : companion.explore.value == nil && companion.explore.failure == nil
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
        let previews = companion.previews(results, sourceName: query.text)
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
        isSearching || tabs.count > 1 || !providerErrors.isEmpty
    }

    /// The kind to search for while searching, or else the landing's tabs,
    /// and the providers that failed to answer.
    private var controls: some View {
        let errors = providerErrors
        return VStack(alignment: .leading, spacing: 10) {
            if isSearching {
                scope
            } else if tabs.count > 1 {
                tabPicker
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

    private var tabPicker: some View {
        Picker(t("companion.title"), selection: Binding(get: { tab }, set: { savedTab = $0 })) {
            ForEach(tabs, id: \.self) { tab in
                Text(t(tab.titleKey)).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 420, alignment: .leading)
        .pageMargins()
    }

    // MARK: - States

    @ViewBuilder
    private var states: some View {
        if query.text.isEmpty {
            if tabs.isEmpty {
                EmptyStateView(title: t("companion.discover.empty"), systemImage: "magnifyingglass")
            } else if !isLandingLoading, groups.isEmpty {
                if let failure = landingFailure {
                    ErrorStateView(message: failure.message(t)) {
                        Task { await retryLanding() }
                    }
                } else {
                    EmptyStateView(title: t("companion.explore.nothing"), systemImage: CompanionSymbols.discovery)
                }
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
            await loadLanding()
            return
        }
        guard state.searched != query || companion.search.value == nil else { return }
        state.searched = query
        await search()
    }

    private func refresh() async {
        if query.text.isEmpty {
            await loadLanding(refresh: true)
        } else {
            await search()
        }
    }

    /// The feeds and the stations at once: neither tab waits for the other.
    private func loadLanding(refresh: Bool = false) async {
        let tabs = tabs
        async let stations: Void = tabs.contains(.stations) ? companion.loadStations(refresh: refresh) : ()
        async let explore: Void = tabs.contains { $0 != .stations } ? companion.loadExplore(refresh: refresh) : ()
        _ = await (stations, explore)
    }

    private var landingFailure: CompanionFailure? {
        tab == .stations
            ? companion.stations.value == nil ? companion.stations.failure : nil
            : companion.explore.value == nil ? companion.explore.failure : nil
    }

    private func retryLanding() async {
        if tab == .stations {
            await companion.loadStations(refresh: true)
        } else {
            await companion.loadExplore(refresh: true)
        }
    }

    /// Searches the providers chosen that search; those that only suggest
    /// or play stations are left out unless nothing else is chosen.
    private func search() async {
        // A provider kept from before may be gone from the server.
        let chosen = query.providers.filter { id in
            companion.capabilities?.providers.contains { $0.id == id } == true
        }
        let searching = chosen.filter { id in searchable.contains { $0.id == id } }
        let providers = searching.isEmpty ? chosen : searching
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

    /// The providers to choose from: those that search, suggest or play
    /// stations, while there is more than one.
    private var filter: CompanionProviderFilter? {
        let providers = companion.capabilities?.providers.filter {
            $0.supportsSearch || !($0.feeds ?? []).isEmpty || $0.stations == true
        } ?? []
        guard providers.count > 1 else { return nil }
        return CompanionProviderFilter(providers: providers, selection: $state.query.providers)
    }

    /// What failed on the tab, of the providers it shows.
    private var landingErrors: [CompanionExploreProviderErrorsItem] {
        let errors = tab == .stations
            ? companion.stations.value?.providerErrors ?? []
            : companion.explore.value?.providerErrors ?? []
        return errors.filter { landingProviders.isEmpty || landingProviders.contains($0.provider) }
    }

    private var providerErrors: [CompanionProviderError] {
        let errors = query.text.isEmpty
            ? landingErrors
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
