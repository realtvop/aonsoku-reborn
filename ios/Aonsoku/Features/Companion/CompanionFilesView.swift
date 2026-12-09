import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

/// The Companion Server's music folder: browse it, filter by name, preview
/// a file through the main player (the folder's audio files as its queue),
/// edit its tags and lyrics, move or rename it, or move it to the trash;
/// and ask Navidrome to scan.
struct CompanionFilesView: View {
    struct Listing: Equatable {
        var path = ""
        var query = ""
    }

    struct Folder {
        var listing = Listing()
        var draft = ""
    }

    @Binding var folder: Folder
    @State private var editing: CompanionSheet<String>?
    @State private var moving: CompanionLibraryEntry?
    @State private var target = ""
    @State private var deleting: CompanionLibraryEntry?
    @State private var isScanning = false
    @FocusState private var isFilterFocused: Bool

    @Environment(CompanionStore.self) private var companion
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale

    var body: some View {
        WithPerceptionTracking {
            AppList {
                Section {
                    breadcrumbs
                    filterField
                    if library?.readOnly == true {
                        Label(t("companion.files.readOnly"), systemImage: "lock")
                            .font(.caption)
                            .themeForeground(.mutedForeground)
                    }
                }
                .listRowSeparator(.hidden)
                .themedRow(plain: true)
                let previews = previewList
                ForEach(entries, id: \.path) { entry in
                    WithPerceptionTracking { row(entry, previews: previews) }
                }
            }
            .listStyle(.plain)
            .overlay { states }
            .appPageAction {
                WithPerceptionTracking {
                    if library?.readOnly == false, companion.capabilities?.navidrome?.scanConfigured == true {
                        Button(t("companion.files.scan"), systemImage: "arrow.clockwise", action: scan)
                            .disabled(isScanning)
                    }
                }
            }
            .refreshable { await load() }
            .task(id: listing) { await load() }
            .sheet(item: $editing) { sheet in
                CompanionFileTagEditor(path: sheet.value)
            }
            .alert(t("companion.files.rename"), isPresented: isMoving, presenting: moving) { entry in
                TextField(t("companion.files.newPath"), text: $target)
                    .appAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button(t("companion.files.move")) { move(entry) }
                Button(t("generic.cancel"), role: .cancel) {}
            }
            .alert(t("companion.files.deleteTitle"), isPresented: isDeleting, presenting: deleting) { entry in
                Button(t("companion.files.delete"), role: .destructive) { trash(entry) }
                Button(t("generic.cancel"), role: .cancel) {}
            } message: { entry in
                Text(t("companion.files.deleteDescription", ["name": entry.rpcName]))
            }
        }
    }

    private var listing: Listing {
        get { folder.listing }
        nonmutating set { folder.listing = newValue }
    }

    private var draft: String {
        get { folder.draft }
        nonmutating set { folder.draft = newValue }
    }

    private var library: CompanionCapabilitiesModulesLibrary? { companion.capabilities?.modules.library }
    private var entries: [CompanionLibraryEntry] { companion.files.value?.rpcEntries ?? [] }
    private var canEditTags: Bool { library?.readOnly == false && library?.tagEditing != false }

    private var breadcrumbs: some View {
        let segments = listing.path.split(separator: "/").map(String.init)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Button(t("companion.files.root")) { open("") }
                    .disabled(segments.isEmpty)
                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .themeForeground(.mutedForeground)
                    Button(segment) { open(segments[...index].joined(separator: "/")) }
                        .disabled(index == segments.count - 1)
                }
            }
            .font(.subheadline)
            .buttonStyle(.borderless)
        }
    }

    private var filterField: some View {
        // The full-width search bar's glass capsule, in the list's row.
        HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.body.weight(.medium))
                .themeForeground(.mutedForeground)
            TextField(t("companion.files.search"), text: $folder.draft)
                .textFieldStyle(.plain)
                .focused($isFilterFocused)
                .appAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { listing.query = draft.trimmingCharacters(in: .whitespacesAndNewlines) }
            if !draft.isEmpty {
                Button {
                    draft = ""
                    listing.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").themeForeground(.mutedForeground)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(t("generic.cancel"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.capsule)
        .onTapGesture { isFilterFocused = true }
        .appInteractiveGlass(in: .capsule)
    }

    @ViewBuilder
    private var states: some View {
        let files = companion.files
        if entries.isEmpty {
            if let failure = files.failure {
                ErrorStateView(message: failure.message(t)) { Task { await load() } }
            } else if files.value == nil || files.isLoading {
                LoadingStateView()
            } else if listing.query.isEmpty {
                EmptyStateView(title: t("companion.files.empty"), systemImage: "folder")
            } else {
                EmptyStateView(
                    title: t("companion.files.noMatches", ["query": listing.query]), systemImage: "magnifyingglass"
                )
            }
        }
    }

    private func row(_ entry: CompanionLibraryEntry, previews: CompanionPreviewList) -> some View {
        let isDirectory = entry.type == .directory
        let label = HStack(spacing: 12) {
            Image(systemName: isDirectory ? "folder.fill" : entry.isAudio ? "music.note" : "doc")
                .font(.title3)
                .foregroundStyle(isDirectory ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.rpcName)
                    .lineLimit(1)
                Text(details(entry))
                    .font(.caption)
                    .themeForeground(.mutedForeground)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        return HStack(spacing: 4) {
            if isDirectory {
                Button { open(entry.path) } label: { label.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
            } else {
                label
            }
            if let song = Self.previewSong(entry) {
                CompanionPreviewButton(song: song, list: previews)
            }
            if entry.isAudio, canEditTags {
                Button { editing = .init(entry.path) } label: {
                    Image(systemName: "pencil")
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(t("companion.runs.editMetadata"))
            }
            if library?.readOnly == false {
                Menu {
                    menuItems(entry)
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel(t("companion.plugins.more"))
            }
        }
        .contextMenu {
            if entry.isAudio, canEditTags {
                Button(t("companion.runs.editMetadata"), systemImage: "pencil") { editing = .init(entry.path) }
            }
            if library?.readOnly == false { menuItems(entry) }
        }
        .themedRow(plain: true)
    }

    @ViewBuilder
    private func menuItems(_ entry: CompanionLibraryEntry) -> some View {
        Button(t("companion.files.rename"), systemImage: "folder") {
            target = entry.path
            moving = entry
        }
        Button(t("companion.files.delete"), systemImage: "trash", role: .destructive) { deleting = entry }
    }

    private func details(_ entry: CompanionLibraryEntry) -> String {
        var parts: [String] = []
        if !listing.query.isEmpty { parts.append(entry.path) }
        if entry.type == .file, let size = entry.sizeBytes { parts.append(size.fileSize) }
        if let date = entry.modifiedAt.companionDate(locale) { parts.append(date) }
        return parts.joined(separator: " · ")
    }

    /// The folder's audio files, which the main player plays as its queue
    /// under the folder's name (Discovery's at the root).
    private var previewList: CompanionPreviewList {
        let name = listing.path.split(separator: "/").last.map(String.init)
        return CompanionPreviewList(
            songs: entries.compactMap { Self.previewSong($0) }, sourceName: name ?? t("companion.title")
        )
    }

    /// An audio file as a preview song, named after the file.
    static func previewSong(_ entry: CompanionLibraryEntry) -> Song? {
        guard entry.isAudio, entry.type == .file else { return nil }
        let title = (entry.rpcName as NSString).deletingPathExtension
        return CompanionPreviewSong.song(
            mediaPath: streamPath(entry.path), title: title.isEmpty ? entry.rpcName : title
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

    private var isMoving: Binding<Bool> {
        Binding(get: { moving != nil }, set: { if !$0 { moving = nil } })
    }

    private var isDeleting: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private func load() async {
        await companion.loadFiles(path: listing.path, query: listing.query)
    }

    private func open(_ path: String) {
        draft = ""
        listing = Listing(path: path, query: "")
    }

    private func move(_ entry: CompanionLibraryEntry) {
        let to = target.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        moving = nil
        guard !to.isEmpty, to != entry.path else { return }
        Task {
            do {
                _ = try await companion.moveFile(from: entry.path, to: to)
                toasts.success("companion.files.moved")
                await load()
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }

    private func trash(_ entry: CompanionLibraryEntry) {
        deleting = nil
        Task {
            do {
                _ = try await companion.trashFile(entry.path)
                toasts.success("companion.files.deleted")
                await load()
            } catch {
                toasts.show(companion: error, t)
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
}

/// Loads a file's tags, lyrics and LRC file, then edits them.
private struct CompanionFileTagEditor: View {
    let path: String

    @State private var metadata: CompanionFileMetadata?

    @Environment(CompanionStore.self) private var companion
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WithPerceptionTracking {
            if let metadata {
                CompanionTagEditor(
                    title: path.split(separator: "/").last.map(String.init) ?? path,
                    tags: Self.tags(metadata), includesLrc: true
                ) { changes in
                    _ = try await companion.updateFile(path, changes: Self.payload(changes))
                }
            } else {
                LoadingStateView()
                    .frame(minWidth: 320, minHeight: 240)
                    .task {
                        do {
                            metadata = try await companion.fileMetadata(path)
                        } catch {
                            toasts.show(companion: error, t)
                            dismiss()
                        }
                    }
            }
        }
    }

    /// The file's tags, with the lyrics the server read beside them.
    static func tags(_ metadata: CompanionFileMetadata) -> CompanionTags {
        var tags = CompanionTags(metadata.tags, lrc: metadata.lrc)
        if let lyrics = metadata.lyrics { tags.lyrics = lyrics }
        return tags
    }

    /// `{ tags, lyrics?, lrc? }`: the tags nested, the texts beside them.
    static func payload(_ changes: [String: Any?]) -> [String: Any?] {
        var tags = changes
        var payload: [String: Any?] = [:]
        if let lyrics = tags.removeValue(forKey: "lyrics") { payload.updateValue(lyrics, forKey: "lyrics") }
        if let lrc = tags.removeValue(forKey: "lrc") { payload.updateValue(lrc, forKey: "lrc") }
        payload.updateValue(tags.mapValues { $0 ?? NSNull() } as [String: Any], forKey: "tags")
        return payload
    }
}
