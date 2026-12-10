import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

/// Where the name filter looks: in the folder open, or in every folder below
/// it too (a search on the server).
enum CompanionFileScope: Hashable {
    case folder
    case subfolders
}

/// A folder of the Companion Server's music folder as a file browser, one
/// page per folder over the one above it, so Back and the swipe back open
/// the parent. The path bar opens the folders above; a folder row pushes
/// it, an audio row plays the folder's audio through the main player, and
/// any other file shows its details. Rows sort by name, date or size,
/// folders first, and the toolbar's field filters them by name, here or in
/// every folder below. The menus, swipes and, on iOS, Select mode rename,
/// move (with a folder picker), group into a new folder and move to the
/// trash; a Mac list selects its rows itself, opens them with a
/// double-click or Return and moves them to the trash with Delete. Writes
/// are hidden while the music folder is read-only.
struct CompanionFilesView: View {
    /// What the page shows, kept by `CompanionToolPage` while it is open.
    struct Folder {
        /// The folder this page lists; empty for the music folder.
        var path = ""
        var draft = ""
        var scope = CompanionFileScope.folder
        /// The search below the folder that the field settled on.
        var search: String?
        /// The entry "Show in Enclosing Folder" opened the folder for.
        var revealed: String?

        /// The open folder's own name; nil for the music folder.
        var name: String? { path.split(separator: "/").last.map(String.init) }
    }

    @Binding var folder: Folder
    @AppStorage("companionFilesSort") private var sort = CompanionFileSort.name
    @AppStorage("companionFilesAscending") private var ascending = true
    @State private var selection = Set<String>()
    @State private var isSelecting = false
    @State private var width: CGFloat = 0
    @State private var renaming: CompanionLibraryEntry?
    @State private var grouping: [CompanionLibraryEntry]?
    @State private var newName = ""
    @State private var moving: CompanionSheet<[CompanionLibraryEntry]>?
    @State private var trashing: [CompanionLibraryEntry]?
    @State private var inspecting: CompanionSheet<CompanionLibraryEntry>?
    @State private var operation: CompanionFileOperation?
    @State private var isScanning = false

    @Environment(CompanionStore.self) private var companion
    @Environment(PlayerStore.self) private var player
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.themeContext) private var theme

    var body: some View {
        WithPerceptionTracking {
            let entries = visibleEntries
            ScrollViewReader { proxy in
                list(entries)
                    .task(id: revealTarget(in: entries)) {
                        await reveal(revealTarget(in: entries), with: proxy)
                    }
            }
            .overlay { states(entries) }
            .appTopBarsBlur()
            .appPinnedTopBar { pathBar }
            .appSafeAreaBar(edge: .bottom) { selectionBar(entries) }
            .refreshable { await load() }
            .task(id: query) { await load() }
            .task(id: searchKey) { await settleSearch() }
            .modifier(dialogs)
            .appPageToolbar {
                ToolbarItemGroup(placement: .appTrailing) {
                    WithPerceptionTracking { toolbarItems }
                }
            } macItems: {
                HStack(spacing: 8) { toolbarItems }
            }
            .appLeadingBarItem(pathInNavigationBar) {
                CompanionPathCrumbs(path: folder.path) { open($0) }
            }
            .appFilterField(text: $folder.draft, prompt: t("companion.files.search"), onSubmit: submit)
        }
    }

    // MARK: - List

    private func list(_ entries: [CompanionLibraryEntry]) -> some View {
        let actions = fileActions
        let layout = rowLayout
        let load = listing
        return AppList(selection: $selection) {
            if isFiltering {
                scopePicker
                    .companionListBlock(top: 4, bottom: 8)
                    .appSelectionDisabled()
            }
            if load.value == nil, load.failure == nil {
                CompanionSkeleton(kind: .rows(10))
                    .companionListBlock()
                    .appSelectionDisabled()
            } else if layout == .columns, !entries.isEmpty {
                CompanionFileHeader(sort: sort, ascending: ascending, isSelecting: isSelecting, choose: choose)
                    .appSelectionDisabled()
            }
            ForEach(entries, id: \.path) { entry in
                WithPerceptionTracking {
                    CompanionFileRow(
                        entry: entry,
                        layout: layout,
                        actions: actions,
                        readsTags: readsTags,
                        showsLocation: isSearch,
                        isSelecting: isSelecting,
                        isSelected: selection.contains(entry.path),
                        isHighlighted: folder.revealed == entry.path
                    ) {
                        toggle(entry)
                    }
                    .themedRow(plain: true)
                    .tag(entry.path)
                }
            }
            if !entries.isEmpty {
                footer(entries)
                    .appSelectionDisabled()
            }
        }
        .appSelectableListStyle()
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .opacity(operation == nil ? 1 : 0.6)
        .disabled(operation != nil)
        .appSelectionMenu(forSelectionType: String.self) { paths in
            CompanionFileMenuItems(entries: entries.filter { paths.contains($0.path) }, actions: actions)
        } primaryAction: { paths in
            openSelection(entries.filter { paths.contains($0.path) })
        }
        .appDeleteCommand(perform: canWrite && !selection.isEmpty && operation == nil ? {
            trashing = entries.filter { selection.contains($0.path) }
        } : nil)
    }

    private var scopePicker: some View {
        Picker(t("companion.files.search"), selection: $folder.scope) {
            Text(t("native.companion.files.scopeFolder")).tag(CompanionFileScope.folder)
            Text(t("native.companion.files.scopeSubfolders")).tag(CompanionFileScope.subfolders)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 360, alignment: .leading)
        .pageMargins()
    }

    private func footer(_ entries: [CompanionLibraryEntry]) -> some View {
        Text(count(of: entries))
            .font(.footnote)
            .monospacedDigit()
            .themeForeground(.mutedForeground)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .companionListBlock()
    }

    /// How many entries show; the folder's whole count when the core could
    /// list only the first of them.
    private func count(of entries: [CompanionLibraryEntry]) -> String {
        if !isFiltering, !isSearch, let listing = listing.value, listing.total > Int64(listing.rpcEntries.count) {
            return t("native.companion.files.itemsOf", [
                "shown": listing.rpcEntries.count.formatted(), "total": listing.total.formatted(),
            ])
        }
        return t("native.companion.files.items", count: entries.count)
    }

    @ViewBuilder
    private func states(_ entries: [CompanionLibraryEntry]) -> some View {
        let load = listing
        if entries.isEmpty, !isSearchPending {
            if load.value == nil {
                if let failure = load.failure {
                    ErrorStateView(message: failure.message(t)) { Task { await self.load() } }
                }
            } else if isFiltering {
                EmptyStateView(
                    title: t("companion.files.noMatches", ["query": filterText]), systemImage: "magnifyingglass"
                )
            } else {
                EmptyStateView(title: t("companion.files.empty"), systemImage: "folder")
            }
        }
    }

    // MARK: - Path bar

    /// The folders down to the one open (in the navigation bar at regular
    /// widths), the progress of a move or of a trip to the trash while one
    /// runs, and whether the folder is read-only. ⌘↑ opens the folder above.
    private var pathBar: some View {
        let isReadOnly = library?.readOnly == true
        return HStack(spacing: 8) {
            if let operation {
                CompanionFileProgress(operation: operation)
                    .pageMargins()
                    .transition(.opacity)
                Spacer(minLength: 0)
            } else if !pathInNavigationBar {
                CompanionPathBar(path: folder.path) { open($0) }
                    .transition(.opacity)
            } else {
                Color.clear.frame(height: 0)
            }
            if isReadOnly {
                Label(t("native.companion.files.readOnly"), systemImage: "lock.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.caption.weight(.semibold))
                    .themeForeground(.mutedForeground)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .themeBackground(.muted, in: Capsule())
                    .fixedSize()
                    .pageMargins()
            }
        }
        .animation(.smooth(duration: 0.2), value: operation == nil)
        .padding(.bottom, operation != nil || !pathInNavigationBar || isReadOnly ? 4 : 0)
        .background {
            Button(t("native.companion.files.enclosingFolder")) { openParent() }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(folder.path.isEmpty)
                .hidden()
                .accessibilityHidden(true)
        }
    }

    // MARK: - Selection

    /// Select mode's bar (iOS): select all or none, how many are chosen, and
    /// what to do with them.
    @ViewBuilder
    private func selectionBar(_ entries: [CompanionLibraryEntry]) -> some View {
        if isSelecting {
            let chosen = entries.filter { selection.contains($0.path) }
            let isAllChosen = !entries.isEmpty && chosen.count == entries.count
            HStack(spacing: 0) {
                Button(t(isAllChosen ? "native.companion.files.deselectAll" : "companion.runs.selectAll")) {
                    selection = isAllChosen ? [] : Set(entries.map(\.path))
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12)
                .frame(minHeight: AppMetrics.touchRowHeight)
                .contentShape(.rect)
                Spacer(minLength: 4)
                Text(t("table.menu.selectedCount", count: chosen.count))
                    .font(.subheadline)
                    .monospacedDigit()
                    .themeForeground(.mutedForeground)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if canWrite {
                    barButton(t("native.companion.files.newFolderWithSelection"), systemImage: "folder.badge.plus") {
                        perform(.group(chosen))
                    }
                    .disabled(chosen.isEmpty || isSearch)
                    barButton(t("native.companion.files.moveTo"), systemImage: "folder") {
                        perform(.move(chosen))
                    }
                    .disabled(chosen.isEmpty)
                    barButton(t("companion.files.delete"), systemImage: "trash") {
                        perform(.trash(chosen))
                    }
                    .tint(theme.palette.destructive)
                    .disabled(chosen.isEmpty)
                }
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 6)
            .appGlass(in: .capsule)
            .pageMargins()
            .padding(.bottom, 8)
            .disabled(operation != nil)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func barButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.medium))
                .frame(width: AppMetrics.touchRowHeight, height: AppMetrics.touchRowHeight)
                .contentShape(.rect)
        }
        .accessibilityLabel(title)
        .help(title)
    }

    private func toggle(_ entry: CompanionLibraryEntry) {
        if selection.contains(entry.path) {
            selection.remove(entry.path)
        } else {
            selection.insert(entry.path)
        }
    }

    private func setSelecting(_ isOn: Bool) {
        withAnimation(.smooth(duration: 0.25)) {
            isSelecting = isOn
            selection = []
        }
    }

    // MARK: - Toolbar

    @ViewBuilder
    private var toolbarItems: some View {
        if isSelecting {
            Button(t("sidebar.done")) { setSelecting(false) }
                .fontWeight(.semibold)
        } else {
            if canSelect {
                Button(t("native.companion.files.select")) { setSelecting(true) }
                    .disabled(visibleEntries.isEmpty)
            }
            Menu {
                WithPerceptionTracking { menuItems }
            } label: {
                Label(t("companion.plugins.more"), systemImage: "ellipsis")
            }
            .help(t("companion.plugins.more"))
        }
    }

    /// The orders, and a Navidrome scan where the server can ask for one.
    @ViewBuilder
    private var menuItems: some View {
        Section(t("native.sort.label")) {
            ForEach(CompanionFileSort.allCases) { option in
                WithPerceptionTracking {
                    SortMenuItem(
                        title: t(option.titleKey),
                        isSelected: sort == option,
                        direction: t(option.directionKey(ascending: ascending))
                    ) {
                        choose(option)
                    }
                }
            }
        }
        if companion.capabilities?.navidrome?.scanConfigured == true {
            Section {
                Button(action: scan) {
                    Label(t("companion.files.scan"), systemImage: "arrow.clockwise")
                }
                .disabled(isScanning)
            }
        }
    }

    /// Sorts by `option`; chosen again, the order turns round.
    private func choose(_ option: CompanionFileSort) {
        if sort == option {
            ascending.toggle()
        } else {
            sort = option
            ascending = option.startsAscending
        }
    }

    // MARK: - Model

    private var library: CompanionCapabilitiesModulesLibrary? { companion.capabilities?.modules.library }
    private var canWrite: Bool { library?.readOnly == false }
    private var canEditTags: Bool { canWrite && library?.tagEditing != false }
    /// Tags are read by the same helper that writes them.
    private var readsTags: Bool { library?.tagEditing != false }
    /// iOS selects in Select mode, which only leads to writes.
    private var canSelect: Bool { canWrite && !AppMetrics.selectsListRows }

    private var filterText: String {
        folder.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isFiltering: Bool { !filterText.isEmpty }

    /// The listing on screen: the folder, or the search below it once the
    /// field settled on one.
    private var query: CompanionFolderQuery {
        CompanionFolderQuery(path: folder.path, query: folder.scope == .subfolders ? folder.search : nil)
    }

    private var listing: CompanionLoad<CompanionLibraryListing> { companion.folder(query) }

    private var isSearch: Bool { query.query != nil }

    /// A search below the folder is about to run for what the field says.
    private var isSearchPending: Bool {
        folder.scope == .subfolders && isFiltering && folder.search != filterText
    }

    /// The listing's entries that match the field, in the chosen order. A
    /// search's results narrow at once while the next search waits.
    private var visibleEntries: [CompanionLibraryEntry] {
        var entries = listing.value?.rpcEntries ?? []
        if isFiltering {
            let text = filterText
            entries = entries.filter { $0.rpcName.localizedStandardContains(text) }
        }
        return sort.sorted(entries, ascending: ascending)
    }

    /// A regular width has room for the path beside Back.
    private var pathInNavigationBar: Bool { sizeClass == .regular }

    private var rowLayout: CompanionFileRowLayout {
        let isWide = width > 0 ? width >= 620 : sizeClass == .regular
        return isWide ? .columns : .stacked
    }

    private var fileActions: CompanionFileActions {
        CompanionFileActions(canWrite: canWrite, canEditTags: canEditTags, isSearch: isSearch) { command in
            perform(command)
        }
    }

    private struct SearchKey: Hashable {
        let path: String
        let scope: CompanionFileScope
        let text: String
    }

    private var searchKey: SearchKey {
        SearchKey(path: folder.path, scope: folder.scope, text: filterText)
    }

    // MARK: - Loading

    private func load() async {
        let query = query
        await companion.loadFolder(query)
        // A folder already on screen stays; say why it did not refresh.
        let load = companion.folder(query)
        if load.value != nil, let failure = load.failure {
            toasts.show(.text(failure.message(t)), style: .error)
        }
    }

    /// Searches the folders below once the field has rested a moment.
    private func settleSearch() async {
        guard folder.scope == .subfolders, isFiltering else {
            if folder.search != nil { folder.search = nil }
            return
        }
        let text = filterText
        guard folder.search != text else { return }
        do {
            try await Task.sleep(for: .milliseconds(350))
        } catch {
            return
        }
        folder.search = text
    }

    /// Return searches the folders below at once.
    private func submit() {
        guard folder.scope == .subfolders, isFiltering else { return }
        folder.search = filterText
    }

    // MARK: - Navigation

    /// Opens `path` on the stack: pushes the folders down to it, or goes
    /// back to it when it is above this one.
    private func open(_ path: String, revealing reveal: String? = nil) {
        if isSelecting { setSelecting(false) }
        if path == folder.path {
            folder.revealed = reveal
        } else {
            router.openCompanionFolder(path, revealing: reveal)
        }
    }

    private func openParent() {
        guard !folder.path.isEmpty else { return }
        open((folder.path as NSString).deletingLastPathComponent)
    }

    /// A double-click or Return on a Mac list's selection: one entry opens
    /// as a tap would; several play their audio.
    private func openSelection(_ entries: [CompanionLibraryEntry]) {
        if entries.count == 1, let entry = entries.first {
            perform(fileActions.primary(entry))
        } else if let audio = entries.first(where: \.isAudio) {
            perform(.play(audio))
        }
    }

    /// The entry to bring into view, once its folder has it.
    private func revealTarget(in entries: [CompanionLibraryEntry]) -> String? {
        guard let path = folder.revealed, entries.contains(where: { $0.path == path }) else { return nil }
        return path
    }

    private func reveal(_ path: String?, with proxy: ScrollViewProxy) async {
        guard let path else { return }
        if AppMetrics.selectsListRows { selection = [path] }
        withAnimation(.smooth) { proxy.scrollTo(path, anchor: .center) }
        do {
            try await Task.sleep(for: .seconds(1.6))
        } catch {
            return
        }
        withAnimation(.smooth) { folder.revealed = nil }
    }

    // MARK: - Commands

    private func perform(_ command: CompanionFileCommand) {
        switch command {
        case let .open(entry):
            open(entry.path)
        case let .play(entry):
            play(entry)
        case let .info(entry):
            inspecting = .init(entry)
        case let .reveal(entry):
            open(entry.parentPath, revealing: entry.path)
        case let .rename(entry):
            newName = entry.rpcName
            renaming = entry
        case let .move(entries):
            moving = .init(entries)
        case let .group(entries):
            newName = t("native.companion.files.newFolder")
            grouping = entries
        case let .trash(entries):
            trashing = entries
        }
    }

    /// Plays the audio on screen from `entry`, under the folder's name, as
    /// Companion previews.
    private func play(_ entry: CompanionLibraryEntry) {
        guard let song = previewSong(entry) else { return }
        var songs = visibleEntries.compactMap(previewSong)
        if !songs.contains(where: { $0.id == song.id }) { songs = [song] }
        let list = CompanionPreviewList(songs: songs, sourceName: folder.name ?? t("companion.files.root"))
        list.play(song, with: player)
    }

    /// An audio file as a preview song, named by its tags once a row read
    /// them, otherwise after the file.
    private func previewSong(_ entry: CompanionLibraryEntry) -> Song? {
        guard entry.isAudio, !entry.isFolder else { return nil }
        let summary = companion.cachedFileSummary(entry.path, modifiedAt: entry.modifiedAt)
        let stem = (entry.rpcName as NSString).deletingPathExtension
        let title = summary?.tags.title.flatMap { $0.isEmpty ? nil : $0 } ?? (stem.isEmpty ? entry.rpcName : stem)
        return CompanionPreviewSong.song(
            mediaPath: Self.streamPath(entry.path),
            title: title,
            artist: summary?.tags.artist,
            album: summary?.tags.album,
            duration: summary?.info.durationSec,
            artworkPath: summary?.hasCover == true ? summary?.coverUrl : nil
        )
    }

    /// The server's stream of a file in the music folder. Every reserved
    /// character is escaped, `+` and `/` included.
    static func streamPath(_ path: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
        return "/v1/library/files/stream?path=\(encoded)"
    }

    /// A name the server takes for one entry: not empty, without a slash,
    /// and neither `.` nor `..`.
    static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name != "." && name != ".."
    }

    private func joined(_ parent: String, _ name: String) -> String {
        parent.isEmpty ? name : "\(parent)/\(name)"
    }

    private func rename(_ entry: CompanionLibraryEntry) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        renaming = nil
        guard !name.isEmpty, name != entry.rpcName else { return }
        guard Self.isValidName(name) else {
            toasts.show(.key("native.companion.files.invalidName"), style: .error)
            return
        }
        let target = joined(entry.parentPath, name)
        run(.move, [(entry, target)], announces: false) {
            folder.revealed = target
        }
    }

    private func group(_ entries: [CompanionLibraryEntry]) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        grouping = nil
        guard !entries.isEmpty, !name.isEmpty else { return }
        guard Self.isValidName(name) else {
            toasts.show(.key("native.companion.files.invalidName"), style: .error)
            return
        }
        let base = joined(folder.path, name)
        run(.move, entries.map { ($0, joined(base, $0.rpcName)) }) {
            folder.revealed = base
        }
    }

    private func move(_ entries: [CompanionLibraryEntry], to destination: String) {
        let moves = entries
            .filter { $0.parentPath != destination }
            .map { ($0, joined(destination, $0.rpcName)) }
        run(.move, moves)
    }

    private func trash(_ entries: [CompanionLibraryEntry]) {
        trashing = nil
        run(.trash, entries.map { ($0, nil) })
    }

    /// Moves entries (to their targets) or moves them to the trash (no
    /// target), one after another with the progress in the path bar, then
    /// says how it went and reloads the folder.
    private func run(
        _ kind: CompanionFileOperation.Kind,
        _ items: [(CompanionLibraryEntry, String?)],
        announces: Bool = true,
        then finish: @escaping () -> Void = {}
    ) {
        guard operation == nil, !items.isEmpty else { return }
        operation = CompanionFileOperation(kind: kind, total: items.count)
        let query = query
        Task {
            var failures: [(name: String, failure: CompanionFailure)] = []
            for (entry, target) in items {
                do {
                    if let target {
                        _ = try await companion.moveFile(from: entry.path, to: target)
                    } else {
                        _ = try await companion.trashFile(entry.path)
                    }
                } catch {
                    let failure = CompanionFailure(error)
                    if !failure.isCancellation { failures.append((entry.rpcName, failure)) }
                }
                operation?.done += 1
            }
            operation = nil
            selection.subtract(items.map(\.0.path))
            if failures.isEmpty {
                if isSelecting { setSelecting(false) }
                if announces { announce(kind, count: items.count) }
                finish()
            } else if let first = failures.first {
                let message = first.failure.status == 409
                    ? t("native.companion.files.exists", ["name": first.name])
                    : first.failure.message(t)
                let text = items.count == 1
                    ? message
                    : t("native.companion.files.failed", count: failures.count, ["message": message])
                toasts.show(.text(text), style: .error)
            }
            await companion.loadFolder(query)
        }
    }

    private func announce(_ kind: CompanionFileOperation.Kind, count: Int) {
        switch kind {
        case .move:
            if count == 1 {
                toasts.success("companion.files.moved")
            } else {
                toasts.show(.text(t("native.companion.files.movedCount", count: count)), style: .success)
            }
        case .trash:
            if count == 1 {
                toasts.success("companion.files.deleted")
            } else {
                toasts.show(.text(t("native.companion.files.trashedCount", count: count)), style: .success)
            }
        }
    }

    private func scan() {
        isScanning = true
        Task {
            defer { isScanning = false }
            do {
                let result = try await companion.scanLibrary()
                toasts.success(result.scanTriggered ? "companion.files.scanStarted" : "companion.runs.scanScheduled")
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }

    // MARK: - Dialogs

    private var dialogs: CompanionFileDialogs {
        CompanionFileDialogs(
            folderPath: folder.path,
            renaming: $renaming,
            grouping: $grouping,
            newName: $newName,
            moving: $moving,
            trashing: $trashing,
            inspecting: $inspecting,
            canEditTags: canEditTags,
            rename: rename,
            group: group,
            move: move,
            trash: trash,
            play: play,
            saved: { Task { await load() } }
        )
    }
}

/// The browser's alerts and sheets: rename, a new folder for the
/// selection, the trash's confirmation, the folder picker and the details.
private struct CompanionFileDialogs: ViewModifier {
    let folderPath: String
    @Binding var renaming: CompanionLibraryEntry?
    @Binding var grouping: [CompanionLibraryEntry]?
    @Binding var newName: String
    @Binding var moving: CompanionSheet<[CompanionLibraryEntry]>?
    @Binding var trashing: [CompanionLibraryEntry]?
    @Binding var inspecting: CompanionSheet<CompanionLibraryEntry>?
    let canEditTags: Bool
    let rename: (CompanionLibraryEntry) -> Void
    let group: ([CompanionLibraryEntry]) -> Void
    let move: ([CompanionLibraryEntry], String) -> Void
    let trash: ([CompanionLibraryEntry]) -> Void
    let play: (CompanionLibraryEntry) -> Void
    let saved: () -> Void

    @Environment(Localizer.self) private var t

    func body(content: Content) -> some View {
        WithPerceptionTracking {
            content
                .alert(t("native.companion.files.rename"), isPresented: shown($renaming), presenting: renaming) { entry in
                    nameField
                    Button(t("native.companion.files.rename")) { rename(entry) }
                    Button(t("generic.cancel"), role: .cancel) {}
                }
                .alert(t("native.companion.files.newFolder"), isPresented: shown($grouping), presenting: grouping) { entries in
                    nameField
                    Button(t("companion.files.move")) { group(entries) }
                    Button(t("generic.cancel"), role: .cancel) {}
                }
                .alert(trashTitle, isPresented: shown($trashing), presenting: trashing) { entries in
                    Button(t("companion.files.delete"), role: .destructive) { trash(entries) }
                    Button(t("generic.cancel"), role: .cancel) {}
                } message: { entries in
                    if entries.count == 1, let entry = entries.first {
                        Text(t("companion.files.deleteDescription", ["name": entry.rpcName]))
                    }
                }
                .sheet(item: $moving) { sheet in
                    CompanionMoveSheet(entries: sheet.value, start: folderPath) { destination in
                        move(sheet.value, destination)
                    }
                }
                .sheet(item: $inspecting) { sheet in
                    CompanionFileInfoSheet(entry: sheet.value, canEditTags: canEditTags, play: play, saved: saved)
                }
        }
    }

    private var nameField: some View {
        TextField(t("table.columns.name"), text: $newName)
            .appAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    private var trashTitle: String {
        let count = trashing?.count ?? 1
        return count == 1 ? t("companion.files.deleteTitle") : t("native.companion.files.trashTitle", count: count)
    }

    private func shown<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}
