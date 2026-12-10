import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

// MARK: - Model

/// What an entry of the music folder is, by its type and extension.
enum CompanionFileKind: Equatable {
    case folder
    case audio
    case image
    case lyrics
    case playlist
    case text
    case archive
    case video
    case other

    init(_ entry: CompanionLibraryEntry) {
        if entry.type == .directory {
            self = .folder
            return
        }
        if entry.isAudio {
            self = .audio
            return
        }
        switch (entry.rpcName as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg", "png", "gif", "webp", "bmp", "heic", "heif", "tif", "tiff", "avif": self = .image
        case "lrc": self = .lyrics
        case "m3u", "m3u8", "pls", "cue": self = .playlist
        case "txt", "nfo", "log", "md", "json", "xml", "yaml", "yml": self = .text
        case "zip", "rar", "7z", "tar", "gz": self = .archive
        case "mp4", "mkv", "mov", "webm", "avi", "m4v": self = .video
        default: self = .other
        }
    }

    var symbol: String {
        switch self {
        case .folder: "folder.fill"
        case .audio: "music.note"
        case .image: "photo"
        case .lyrics: "text.quote"
        case .playlist: "music.note.list"
        case .text: "doc.text"
        case .archive: "doc.zipper"
        case .video: "film"
        case .other: "doc"
        }
    }
}

extension CompanionLibraryEntry {
    var isFolder: Bool { type == .directory }

    /// The folder it is in; empty at the top of the music folder.
    var parentPath: String { (path as NSString).deletingLastPathComponent }

    /// The ID of its preview song, whether or not it is audio.
    var previewSongId: String {
        CompanionPreviewSong.songId(mediaPath: CompanionFilesView.streamPath(path))
    }
}

/// How the browser orders a folder. Folders always come first.
enum CompanionFileSort: String, CaseIterable, Identifiable {
    case name
    case modified
    case size

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .name: "table.columns.name"
        case .modified: "native.companion.files.modified"
        case .size: "table.columns.size"
        }
    }

    /// The way an order runs when it is first chosen: names A to Z, the
    /// newest and the largest first.
    var startsAscending: Bool { self == .name }

    func directionKey(ascending: Bool) -> String {
        switch self {
        case .name: ascending ? "native.sort.aToZ" : "native.sort.zToA"
        case .modified: ascending ? "native.sort.oldestFirst" : "native.sort.newestFirst"
        case .size: ascending ? "table.sort.asc" : "table.sort.desc"
        }
    }

    /// `entries` in this order, folders first.
    func sorted(_ entries: [CompanionLibraryEntry], ascending: Bool) -> [CompanionLibraryEntry] {
        entries.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            let order: ComparisonResult
            switch self {
            case .name:
                order = a.rpcName.localizedStandardCompare(b.rpcName)
            case .modified:
                // ISO 8601 times from one server sort as text.
                order = a.modifiedAt == b.modifiedAt ? .orderedSame
                    : a.modifiedAt < b.modifiedAt ? .orderedAscending : .orderedDescending
            case .size:
                let left = a.sizeBytes ?? 0
                let right = b.sizeBytes ?? 0
                order = left == right ? .orderedSame : left < right ? .orderedAscending : .orderedDescending
            }
            if order == .orderedSame {
                return a.rpcName.localizedStandardCompare(b.rpcName) == .orderedAscending
            }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }
}

/// What a file row or menu asks the browser to do.
enum CompanionFileCommand {
    case open(CompanionLibraryEntry)
    case play(CompanionLibraryEntry)
    case info(CompanionLibraryEntry)
    /// Opens the folder a search result is in, with the result shown.
    case reveal(CompanionLibraryEntry)
    case rename(CompanionLibraryEntry)
    case move([CompanionLibraryEntry])
    /// Moves the entries into a new folder beside them.
    case group([CompanionLibraryEntry])
    case trash([CompanionLibraryEntry])
}

/// What the file menus and rows offer, and where their choices go.
struct CompanionFileActions {
    var canWrite: Bool
    var canEditTags: Bool
    /// The entries come from a search below the folder.
    var isSearch: Bool
    let perform: (CompanionFileCommand) -> Void

    /// A tap, a double-click or Return: a folder opens, audio plays, and any
    /// other file shows its details.
    func primary(_ entry: CompanionLibraryEntry) -> CompanionFileCommand {
        switch CompanionFileKind(entry) {
        case .folder: .open(entry)
        case .audio: .play(entry)
        default: .info(entry)
        }
    }
}

// MARK: - Menu

/// The actions on one entry or several, in its context menu, its "…" menu
/// and, on a Mac, the selection's menu.
struct CompanionFileMenuItems: View {
    let entries: [CompanionLibraryEntry]
    let actions: CompanionFileActions

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            if entries.count == 1, let entry = entries.first {
                single(entry)
            } else if !entries.isEmpty {
                several
            }
        }
    }

    @ViewBuilder
    private func single(_ entry: CompanionLibraryEntry) -> some View {
        let kind = CompanionFileKind(entry)
        Section {
            switch kind {
            case .folder:
                Button { actions.perform(.open(entry)) } label: {
                    Label(t("native.companion.files.open"), systemImage: "folder")
                }
            case .audio:
                let isPlaying = player.currentSong?.id == entry.previewSongId && player.isPlaying
                Button { actions.perform(.play(entry)) } label: {
                    Label(
                        t(isPlaying ? "player.tooltips.pause" : "options.play"),
                        systemImage: isPlaying ? "pause.fill" : "play.fill"
                    )
                }
            default:
                EmptyView()
            }
            if kind != .folder {
                Button { actions.perform(.info(entry)) } label: {
                    if kind == .audio, actions.canEditTags {
                        Label(t("companion.runs.editMetadata"), systemImage: "tag")
                    } else {
                        Label(t("options.info"), systemImage: "info.circle")
                    }
                }
            }
            if actions.isSearch {
                Button { actions.perform(.reveal(entry)) } label: {
                    Label(t("native.companion.files.reveal"), systemImage: "doc.text.magnifyingglass")
                }
            }
        }
        if actions.canWrite {
            Section {
                Button { actions.perform(.rename(entry)) } label: {
                    Label(t("native.companion.files.rename"), systemImage: "pencil")
                }
                Button { actions.perform(.move([entry])) } label: {
                    Label(t("native.companion.files.moveTo"), systemImage: "folder")
                }
            }
            Section {
                Button(role: .destructive) { actions.perform(.trash([entry])) } label: {
                    Label(t("companion.files.delete"), systemImage: "trash")
                }
            }
        }
    }

    @ViewBuilder
    private var several: some View {
        if let first = entries.first(where: { CompanionFileKind($0) == .audio }) {
            Section {
                Button { actions.perform(.play(first)) } label: {
                    Label(t("options.play"), systemImage: "play.fill")
                }
            }
        }
        if actions.canWrite {
            Section {
                Button { actions.perform(.move(entries)) } label: {
                    Label(t("native.companion.files.moveTo"), systemImage: "folder")
                }
                if !actions.isSearch {
                    Button { actions.perform(.group(entries)) } label: {
                        Label(t("native.companion.files.newFolderWithSelection"), systemImage: "folder.badge.plus")
                    }
                }
            }
            Section {
                Button(role: .destructive) { actions.perform(.trash(entries)) } label: {
                    Label(t("companion.files.delete"), systemImage: "trash")
                }
            }
        }
    }
}

// MARK: - Row

/// Stacked rows on a phone; columns in a wide window.
enum CompanionFileRowLayout: Equatable {
    case stacked
    case columns
}

/// The widths of a wide list's columns, which its header shares.
enum CompanionFileColumns {
    static let modified: CGFloat = 132
    static let size: CGFloat = 76
    static let duration: CGFloat = 52
    static let spacing: CGFloat = 12
}

/// An entry of the music folder: its icon or cover, its name, and what the
/// server and its tags say about it. On iOS a tap opens, plays or shows it,
/// a swipe moves it or moves it to the trash, and its "…" and context menus
/// have the rest; in Select mode a tap selects it. In a Mac list, which
/// selects its rows, the list's own menu and double-click act on them, and
/// the pointer shows the "…" button and a play button over audio.
struct CompanionFileRow: View {
    let entry: CompanionLibraryEntry
    let layout: CompanionFileRowLayout
    let actions: CompanionFileActions
    /// Reads tags and covers for audio rows.
    var readsTags = true
    /// Search results say which folder they are in.
    var showsLocation = false
    var isSelecting = false
    var isSelected = false
    /// Briefly marks the entry "Show in Enclosing Folder" went to.
    var isHighlighted = false
    var toggle: () -> Void = {}

    @Environment(CompanionStore.self) private var companion
    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale
    @Environment(\.appRowsSelectable) private var rowsSelectable
    @Environment(\.themeContext) private var theme
    @State private var summary: CompanionFileMetadata?
    @State private var isHovered = false

    var body: some View {
        WithPerceptionTracking {
            let kind = CompanionFileKind(entry)
            ZStack(alignment: .trailing) {
                activation(kind)
                if !isSelecting {
                    menuButton
                }
            }
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .themeFill(.accent)
                        .padding(.horizontal, -8)
                        .transition(.opacity)
                }
            }
            .listRowSeparator(.hidden)
            .albumListRowInsets(vertical: 2, selectable: rowsSelectable)
            .modifier(FileRowContextMenu(isEnabled: !rowsSelectable && !isSelecting) {
                CompanionFileMenuItems(entries: [entry], actions: actions)
            })
            .appSwipeActions(edge: .trailing, allowsFullSwipe: false) {
                if !isSelecting, actions.canWrite {
                    Button { actions.perform(.trash([entry])) } label: {
                        Label(t("companion.files.delete"), systemImage: "trash")
                    }
                    .tint(.red)
                    Button { actions.perform(.move([entry])) } label: {
                        Label(t("native.companion.files.moveTo"), systemImage: "folder")
                    }
                    .tint(.indigo)
                }
            }
            .appSwipeActions(edge: .leading, allowsFullSwipe: true) {
                if !isSelecting, kind != .folder {
                    Button { actions.perform(.info(entry)) } label: {
                        if kind == .audio, actions.canEditTags {
                            Label(t("companion.runs.editMetadata"), systemImage: "tag")
                        } else {
                            Label(t("options.info"), systemImage: "info.circle")
                        }
                    }
                    .tint(.accentColor)
                }
            }
            .onHover { isHovered = $0 }
            .task(id: summaryKey) { await loadSummary(kind) }
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }

    // MARK: Activation

    @ViewBuilder
    private func activation(_ kind: CompanionFileKind) -> some View {
        if rowsSelectable {
            content(kind)
                .padding(.trailing, AppMetrics.iconButton + 4)
                .frame(minHeight: AppMetrics.selectableSongArtwork)
                .contentShape(.rect)
        } else {
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            Button {
                if isSelecting {
                    toggle()
                } else {
                    actions.perform(actions.primary(entry))
                }
            } label: {
                content(kind)
                    .padding(.leading, 8)
                    .padding(.trailing, isSelecting ? 8 : AppMetrics.iconButton + 4)
                    .frame(minHeight: AppMetrics.rowHeight)
                    .padding(.vertical, 2)
                    .contentShape(.interaction, shape)
                    .contentShape(.hoverEffect, shape)
            }
            .buttonStyle(.touchFeedback)
            .hoverEffect(.highlight)
            // The highlight reaches past the margins; the text stays on them.
            .padding(.leading, -8)
        }
    }

    @ViewBuilder
    private func content(_ kind: CompanionFileKind) -> some View {
        HStack(spacing: 12) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(theme.palette.mutedForeground))
                    .frame(width: 24)
                    .animation(.snappy(duration: 0.15), value: isSelected)
            }
            CompanionFileIcon(
                kind: kind,
                coverPath: summary?.hasCover == true ? summary?.coverUrl : nil,
                isCurrent: isCurrent,
                side: iconSide,
                play: showsHoverPlay(kind) ? { actions.perform(.play(entry)) } : nil
            )
            switch layout {
            case .stacked:
                VStack(alignment: .leading, spacing: 2) {
                    name
                    if let subtitle = stackedSubtitle(kind) {
                        Text(subtitle)
                            .font(.footnote)
                            .themeForeground(.mutedForeground)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                if let duration {
                    Text(duration)
                        .font(.footnote)
                        .monospacedDigit()
                        .themeForeground(.mutedForeground)
                }
            case .columns:
                VStack(alignment: .leading, spacing: 2) {
                    name
                    if let subtitle = columnSubtitle(kind) {
                        Text(subtitle)
                            .font(.footnote)
                            .themeForeground(.mutedForeground)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                column(entry.modifiedAt.companionDate(locale) ?? "", width: CompanionFileColumns.modified)
                column(entry.isFolder ? "—" : entry.sizeBytes?.fileSize ?? "—", width: CompanionFileColumns.size)
                column(duration ?? "", width: CompanionFileColumns.duration)
            }
        }
    }

    private var name: some View {
        Text(entry.rpcName)
            .font(.callout.weight(.medium))
            .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary))
            .lineLimit(1)
            .truncationMode(.middle)
            .help(entry.rpcName)
    }

    private func column(_ text: String, width: CGFloat) -> some View {
        Text(text)
            .font(.footnote)
            .monospacedDigit()
            .themeForeground(.mutedForeground)
            .lineLimit(1)
            .frame(width: width, alignment: .trailing)
    }

    // MARK: Menu button

    private var menuButton: some View {
        let label = t("playlist.buttons.options", ["name": entry.rpcName])
        return Menu {
            CompanionFileMenuItems(entries: [entry], actions: actions)
        } label: {
            Image(systemName: "ellipsis")
                .font(.subheadline.weight(.semibold))
                .themeForeground(.mutedForeground)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .appRowMenuStyle()
        .opacity(!AppMetrics.revealsRowMenuOnHover || isHovered ? 1 : 0)
        .contentShape([.interaction, .hoverEffect], Circle())
        .hoverEffect(.highlight)
        .frame(width: AppMetrics.iconButton, height: AppMetrics.iconButton)
        .accessibilityLabel(label)
        .help(label)
    }

    // MARK: Details

    private var iconSide: CGFloat {
        rowsSelectable ? AppMetrics.selectableSongArtwork : AppMetrics.rowArtwork(mobileSize: 40)
    }

    private var isCurrent: Bool {
        entry.isAudio && player.currentSong?.id == entry.previewSongId
    }

    /// A Mac row under the pointer plays its audio from a button over the
    /// icon, as a song row does.
    private func showsHoverPlay(_ kind: CompanionFileKind) -> Bool {
        rowsSelectable && isHovered && kind == .audio && !isCurrent
    }

    private var duration: String? {
        guard let seconds = summary?.info.durationSec, seconds > 0 else { return nil }
        return Formatters.clock(seconds)
    }

    /// Where a search result is: its folder, or the music folder.
    private var location: String {
        entry.parentPath.isEmpty ? t("companion.files.root") : entry.parentPath
    }

    private func stackedSubtitle(_ kind: CompanionFileKind) -> String? {
        var parts: [String] = []
        if showsLocation { parts.append(location) }
        switch kind {
        case .folder:
            if !showsLocation, let date = entry.modifiedAt.companionDate(locale) { parts.append(date) }
        case .audio:
            if let artist = summary?.tags.artist, !artist.isEmpty, !showsLocation { parts.append(artist) }
            if let codec = summary?.info.codec, !codec.isEmpty { parts.append(codec.uppercased()) }
            if let size = entry.sizeBytes { parts.append(size.fileSize) }
        default:
            if let size = entry.sizeBytes { parts.append(size.fileSize) }
            if !showsLocation, let date = entry.modifiedAt.companionDate(locale) { parts.append(date) }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func columnSubtitle(_ kind: CompanionFileKind) -> String? {
        var parts: [String] = []
        if showsLocation { parts.append(location) }
        if kind == .audio, let tags = summary?.tags.subtitle { parts.append(tags) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Tags

    private var summaryKey: String {
        "\(entry.path)\n\(entry.modifiedAt)\n\(readsTags)"
    }

    /// Reads the tags of an audio file once it has stayed on screen a
    /// moment, so a fast scroll asks the server for nothing.
    private func loadSummary(_ kind: CompanionFileKind) async {
        guard kind == .audio, readsTags else {
            summary = nil
            return
        }
        if let cached = companion.cachedFileSummary(entry.path, modifiedAt: entry.modifiedAt) {
            summary = cached
            return
        }
        summary = nil
        do {
            try await Task.sleep(for: .milliseconds(150))
        } catch {
            return
        }
        summary = await companion.fileSummary(entry.path, modifiedAt: entry.modifiedAt)
    }
}

/// A row's own context menu, which a Mac list that selects its rows
/// replaces with the menu for its selection, and Select mode turns off.
private struct FileRowContextMenu<Items: View>: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder let items: () -> Items

    func body(content: Content) -> some View {
        if isEnabled {
            content.contextMenu { items() }
        } else {
            content
        }
    }
}

// MARK: - Icon

/// A folder's symbol, an audio file's cover, or the symbol of what a file
/// is on a tile. The preview playing shows the equalizer over it.
struct CompanionFileIcon: View {
    let kind: CompanionFileKind
    var coverPath: String?
    var isCurrent = false
    let side: CGFloat
    /// A play button over the icon, under the pointer.
    var play: (() -> Void)?

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            ZStack {
                switch kind {
                case .folder:
                    Image(systemName: kind.symbol)
                        .font(.system(size: side * 0.64))
                        .foregroundStyle(.tint)
                        .frame(width: side, height: side)
                case .audio:
                    CompanionArtwork(path: coverPath, size: side, symbol: kind.symbol)
                default:
                    ZStack {
                        ArtworkShape().themeFill(.muted)
                        Image(systemName: kind.symbol)
                            .font(.system(size: side * 0.4))
                            .themeForeground(.mutedForeground)
                    }
                    .frame(width: side, height: side)
                }
                if isCurrent {
                    ArtworkShape()
                        .fill(.black.opacity(0.4))
                        .frame(width: side, height: side)
                    CompanionPlaybackMark(size: side * 0.42)
                        .foregroundStyle(.white)
                        .environment(\.colorScheme, .dark)
                } else if let play {
                    ArtworkShape()
                        .fill(.black.opacity(0.35))
                        .frame(width: side, height: side)
                    Button(action: play) {
                        Image(systemName: "play.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: side, height: side)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(t("options.play"))
                    .accessibilityLabel(t("options.play"))
                }
            }
            .frame(width: side, height: side)
        }
    }
}

// MARK: - Header

/// The titles of a wide list's columns. A click sorts by one; again, it
/// turns the order round.
struct CompanionFileHeader: View {
    let sort: CompanionFileSort
    let ascending: Bool
    /// Leaves room for the rows' checkmarks in Select mode.
    var isSelecting = false
    let choose: (CompanionFileSort) -> Void

    @Environment(Localizer.self) private var t
    @Environment(\.appRowsSelectable) private var rowsSelectable
    @Environment(\.themeContext) private var theme

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 12) {
                title(.name)
                    .padding(.leading, iconSide + 12 + (isSelecting ? 36 : 0))
                    .frame(maxWidth: .infinity, alignment: .leading)
                title(.modified)
                    .frame(width: CompanionFileColumns.modified, alignment: .trailing)
                title(.size)
                    .frame(width: CompanionFileColumns.size, alignment: .trailing)
                Text(t("table.columns.duration"))
                    .lineLimit(1)
                    .frame(width: CompanionFileColumns.duration, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
            .themeForeground(.mutedForeground)
            .padding(.trailing, AppMetrics.iconButton + 4)
            .padding(.top, 4)
            .listRowSeparator(.hidden)
            .albumListRowInsets(vertical: 0, selectable: rowsSelectable)
            .themedRow(plain: true)
        }
    }

    private var iconSide: CGFloat {
        rowsSelectable ? AppMetrics.selectableSongArtwork : AppMetrics.rowArtwork(mobileSize: 40)
    }

    private func title(_ column: CompanionFileSort) -> some View {
        Button {
            choose(column)
        } label: {
            HStack(spacing: 3) {
                Text(t(column.titleKey))
                    .lineLimit(1)
                if sort == column {
                    Image(systemName: ascending ? "chevron.up" : "chevron.down")
                        .imageScale(.small)
                }
            }
            .foregroundStyle(sort == column ? Color.primary : theme.palette.mutedForeground)
            .frame(minHeight: AppMetrics.rowHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .accessibilityAddTraits(sort == column ? .isSelected : [])
    }
}
