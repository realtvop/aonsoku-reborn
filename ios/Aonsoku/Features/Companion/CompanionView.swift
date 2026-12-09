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
                    ForEach(companion.search.value?.providerErrors ?? [], id: \.provider) { error in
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
                if !query.text.isEmpty, let results = companion.search.value?.results {
                    let previews = CompanionPreviewList(
                        songs: results.compactMap(\.previewSong), sourceName: query.text
                    )
                    ForEach(results, id: \.rowId) { result in
                        WithPerceptionTracking {
                            CompanionResultRow(
                                result: result, providerName: providerName(result.provider),
                                previews: previews,
                                canDownload: companion.capabilities?.modules.workflow.enabled == true
                            ) {
                                download = CompanionTriggerRequest(
                                    workflowId: result.recommendedWorkflowId,
                                    inputs: result.sourceUrl.map { ["url": $0] } ?? [:]
                                )
                            }
                        }
                    }
                    .opacity(companion.search.isLoading ? 0.6 : 1)
                }
            }
            .listStyle(.plain)
            .overlay { states }
            .task(id: query) {
                guard !query.text.isEmpty else { return companion.clearSearch() }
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
            EmptyView()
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

    private func providerName(_ id: String) -> String {
        companion.capabilities?.providers.first { $0.id == id }?.rpcName ?? id
    }

    private func submit() {
        let text = state.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        query.text = text
    }
}

extension CompanionDiscoveryResult {
    var rowId: String { "\(provider):\(externalId)" }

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

/// A search result: its art and names, a preview and a download.
private struct CompanionResultRow: View {
    let result: CompanionDiscoveryResult
    let providerName: String
    let previews: CompanionPreviewList
    let canDownload: Bool
    let download: () -> Void

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 12) {
                CompanionArtwork(path: result.artworkUrl, size: 48, symbol: symbol)
                VStack(alignment: .leading, spacing: 3) {
                    Text(result.title)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if let subtitle = subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .themeForeground(.mutedForeground)
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        Text(providerName)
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
                if let song = result.previewSong {
                    CompanionPreviewButton(song: song, list: previews)
                }
                if canDownload, result.sourceUrl != nil {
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
                if canDownload, result.sourceUrl != nil {
                    Button(t("companion.discover.download"), systemImage: "arrow.down.circle", action: download)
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

    private var symbol: String {
        switch result.type {
        case .track: "music.note"
        case .album: "square.stack"
        case .playlist: "music.note.list"
        }
    }

    private var subtitle: String? {
        let parts = [result.artist, result.album].compactMap { $0?.isEmpty == false ? $0 : nil }
        return parts.isEmpty ? result.sourceUrl : parts.joined(separator: " · ")
    }
}
