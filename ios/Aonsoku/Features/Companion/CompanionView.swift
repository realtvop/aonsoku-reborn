import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

/// Discovery, the Companion Server's hub: browse and search across its
/// providers, with Runs, Files and Settings one page away in its toolbar.
/// Until a server is set up it is only the form that connects one.
struct CompanionView: View {
    @State private var search = CompanionDiscoverView.Search()

    @Environment(CompanionStore.self) private var companion
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Group {
                if !companion.isConfigured {
                    CompanionSettingsView()
                        .themedBackground(grouped: true)
                } else if companion.isConnected {
                    CompanionDiscoverView(state: $search)
                } else {
                    CompanionUnavailableView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .themedBackground()
                        .companionPagesToolbar()
                }
            }
            .padListNavigationChrome(t("companion.title"))
            .task {
                if case .failed = companion.status { await companion.refresh() }
            }
        }
    }
}

/// Runs, Files or Settings, as a page Discovery's toolbar pushes, or a
/// folder Files pushes over the one above it. Without a reachable server
/// Runs and Files say so, with Settings one tap away.
struct CompanionToolPage: View {
    let page: CompanionPage

    @State private var folder: CompanionFilesView.Folder

    init(page: CompanionPage, folder path: String = "", reveal: String? = nil) {
        self.page = page
        _folder = State(initialValue: CompanionFilesView.Folder(path: path, revealed: reveal))
    }

    @Environment(CompanionStore.self) private var companion
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Group {
                switch page {
                case .settings, .discover:
                    CompanionSettingsView()
                case .runs where companion.isConnected:
                    CompanionRunsView()
                case .files where companion.isConnected:
                    CompanionFilesView(folder: $folder)
                case .runs, .files:
                    CompanionUnavailableView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .themedBackground(grouped: page == .settings)
            // Files is titled after the folder open, inline: its path bar is
            // pinned under the title.
            .padListNavigationChrome(title, displayMode: page == .files ? .inline : .large)
            .task {
                if case .failed = companion.status { await companion.refresh() }
            }
        }
    }

    private var title: String {
        if page == .files, companion.isConnected, let name = folder.name { return name }
        return t("companion.tabs.\(page.rawValue)")
    }
}

/// The providers Discovery can narrow its landing and searches to, and the
/// ones chosen: all of them while none is.
struct CompanionProviderFilter {
    let providers: [CompanionProvider]
    let selection: Binding<Set<String>>
}

extension View {
    /// Discovery's toolbar: the providers' filter, Runs, with how many are
    /// under way, Files, and Settings, with how many plugin updates wait.
    func companionPagesToolbar(filter: CompanionProviderFilter? = nil) -> some View {
        modifier(CompanionPagesToolbar(filter: filter))
    }
}

private struct CompanionPagesToolbar: ViewModifier {
    let filter: CompanionProviderFilter?

    @Environment(CompanionStore.self) private var companion
    @Environment(Localizer.self) private var t

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content
                .appPageToolbar {
                    if let filter {
                        ToolbarItem(placement: .appTrailing) {
                            CompanionProviderMenu(filter: filter)
                                .tint(nil)
                        }
                        if #available(iOS 26, macOS 26, *) {
                            ToolbarSpacer(.fixed, placement: .appTrailing)
                        }
                    }
                    ToolbarItemGroup(placement: .appTrailing) {
                        links
                    }
                } macItems: {
                    HStack(spacing: 8) {
                        if let filter { CompanionProviderMenu(filter: filter) }
                        AppTopBarGroup { links }
                    }
                }
                .task {
                    // The badge counts the runs the store knows.
                    if companion.isConnected, companion.capabilities?.modules.workflow.enabled == true,
                       companion.runs.value == nil {
                        await companion.loadRuns()
                    }
                }
        }
    }

    @ViewBuilder
    private var links: some View {
        if companion.isConnected {
            link(.runs, systemImage: "list.bullet.rectangle", count: activeRuns)
            link(.files, systemImage: "folder", count: 0)
        }
        link(.settings, systemImage: "gearshape", count: companion.pluginUpdateCount)
    }

    private func link(_ page: CompanionPage, systemImage: String, count: Int) -> some View {
        WithPerceptionTracking {
            let title = t("companion.tabs.\(page.rawValue)")
            AppNavigationLink(route: .companionPage(page)) {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: systemImage)
                        .overlay(alignment: .topTrailing) {
                            CompanionCountBadge(count: count, isSmall: true)
                                .alignmentGuide(.top) { $0.height * 0.55 }
                                .alignmentGuide(.trailing) { $0.width * 0.45 }
                                .allowsHitTesting(false)
                        }
                }
            }
            .tint(nil)
            .help(title)
            .accessibilityValue(count > 0 ? String(count) : "")
        }
    }

    /// Runs under way, as far as the store knows: its list, updated by the
    /// runs it follows.
    private var activeRuns: Int {
        var runs = [String: CompanionRun]()
        for run in companion.runs.value ?? [] { runs[run.id] = run }
        runs.merge(companion.liveRuns) { _, live in live }
        return runs.values.filter(\.status.isActive).count
    }
}

/// Which providers Discovery shows, with a check on each one chosen. Its
/// symbol fills while it narrows them.
private struct CompanionProviderMenu: View {
    let filter: CompanionProviderFilter

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let selection = filter.selection
            Menu {
                Toggle(isOn: Binding(
                    get: { selection.wrappedValue.isEmpty },
                    set: { if $0 { selection.wrappedValue = [] } }
                )) {
                    Text(t("companion.discover.allProviders"))
                }
                Divider()
                ForEach(filter.providers, id: \.id) { provider in
                    Toggle(isOn: Binding(
                        get: { selection.wrappedValue.contains(provider.id) },
                        set: { isOn in
                            if isOn {
                                selection.wrappedValue.insert(provider.id)
                            } else {
                                selection.wrappedValue.remove(provider.id)
                            }
                        }
                    )) {
                        Text(provider.rpcName)
                    }
                    .disabled(provider.status == .unavailable)
                }
            } label: {
                label(isFiltered: !selection.wrappedValue.isEmpty)
            }
            .help(t("companion.settings.providers"))
        }
    }

    @ViewBuilder
    private func label(isFiltered: Bool) -> some View {
        let label = Label(
            t("companion.settings.providers"),
            systemImage: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease"
        )
        #if os(macOS)
        // As the library's menu: an explicit .primary would keep the glyph
        // dark in an inactive window, so only the filter tints it.
        if isFiltered {
            label.foregroundStyle(.tint)
        } else {
            label
        }
        #else
        label.foregroundStyle(isFiltered ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        #endif
    }
}
