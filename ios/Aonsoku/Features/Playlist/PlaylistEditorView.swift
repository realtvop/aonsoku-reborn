import AonsokuKit
import Perception
import SwiftUI

/// Creates a playlist, with the songs it was started from, or edits a
/// playlist's name, description and visibility. Where the playlist's page
/// does not move its songs by dragging, editing a playlist of two songs or
/// more also lists them, read from the server, to put in order: Save sends
/// the fields and then, when it changed, the order.
struct PlaylistEditorView: View {
    enum Mode {
        case create(songs: [Song])
        /// `editsOrder`: the form also puts the songs in order. Whoever
        /// presents the form decides, as the sheet's own size class is
        /// compact even over a wide iPad page.
        case edit(Playlist, editsOrder: Bool)
    }

    let mode: Mode

    @State private var name: String
    @State private var comment: String
    @State private var isPublic: Bool
    @State private var isSaving = false
    /// Validation shows once the name was edited or saving was attempted.
    @State private var showsValidation = false
    /// The fields as this form last saved them, so a retry after a failed
    /// order does not send them again.
    @State private var savedFields: PlaylistFields?
    /// The songs in the order on screen.
    @State private var entries: [PlaylistOrderEntry] = []
    /// The song IDs in the order they were read in.
    @State private var loadedIds: [String] = []
    @State private var orderPhase: LoadPhase = .idle
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case name
        case comment
    }

    private struct PlaylistFields: Equatable {
        let name: String
        let comment: String
        let isPublic: Bool
    }

    @Environment(PlaylistsStore.self) private var playlists
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.dismiss) private var dismiss

    init(mode: Mode) {
        self.mode = mode
        switch mode {
        case let .create(songs):
            _name = State(initialValue: Self.suggestedName(for: songs))
            _comment = State(initialValue: "")
            _isPublic = State(initialValue: false)
        case let .edit(playlist, _):
            _name = State(initialValue: playlist.name)
            _comment = State(initialValue: playlist.comment ?? "")
            _isPublic = State(initialValue: playlist.isPublic)
        }
    }

    var body: some View {
        WithPerceptionTracking {
            AppEditorStack {
                WithPerceptionTracking {
                    ThemedForm {
                        WithPerceptionTracking {
                            Section {
                                TextField(
                                    t("playlist.form.labels.name"),
                                    text: $name,
                                    prompt: Text(t("playlist.form.labels.name"))
                                )
                                .appFormFieldLabelHidden()
                                .focused($focusedField, equals: .name)
                                .submitLabel(.next)
                                .onSubmit { focusedField = .comment }
                            } header: {
                                Text(t("playlist.form.labels.name"))
                            } footer: {
                                if showsValidation, !isNameValid {
                                    Text(t("playlist.form.validations.nameLength"))
                                        .foregroundStyle(.red)
                                }
                            }
                            Section {
                                TextField(
                                    t("playlist.form.labels.comment"),
                                    text: $comment,
                                    prompt: Text(t("playlist.form.labels.comment")),
                                    axis: .vertical
                                )
                                .appFormFieldLabelHidden()
                                .lineLimit(3 ... 8)
                                .focused($focusedField, equals: .comment)
                            } header: {
                                Text(t("playlist.form.labels.comment"))
                            } footer: {
                                Text(t("playlist.form.labels.commentDescription"))
                            }
                            Section {
                                Toggle(t("playlist.form.labels.isPublic"), isOn: $isPublic)
                            } footer: {
                                Text(t("playlist.form.labels.isPublicDescription"))
                            }
                            if showsOrder {
                                orderSection
                            }
                        }
                    }
                    // The songs' handles; only rows with `onMove` get one.
                    .appAlwaysEditing(showsOrder)
                    .disabled(isSaving)
                    .navigationTitle(t(isCreating ? "playlist.form.create.title" : "playlist.form.edit.title"))
                    .appTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            WithPerceptionTracking {
                                AppCancelButton {
                                    dismiss()
                                }
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            WithPerceptionTracking {
                                if isSaving {
                                    ProgressView()
                                } else {
                                    AppSaveButton(
                                        title: t(isCreating ? "playlist.form.create.button" : "playlist.form.edit.button"),
                                        action: save
                                    )
                                    .disabled(showsValidation && !isNameValid)
                                }
                            }
                        }
                    }
                    .appOnChange(of: name) {
                        showsValidation = true
                    }
                }
            }
            .interactiveDismissDisabled(isSaving || changedOrder != nil)
            .onAppear {
                if isCreating {
                    focusedField = .name
                }
            }
            .task {
                await loadOrder()
            }
        }
    }

    /// The songs to drag once they are read; until then a spinner, or the
    /// failure to read them, and the fields save on their own.
    @ViewBuilder
    private var orderSection: some View {
        switch orderPhase {
        case .idle, .loading:
            Section {
                ProgressView()
                    .frame(maxWidth: .infinity)
            }
        case let .failed(message):
            Section {
                ErrorStateView(message: message) {
                    Task { await loadOrder() }
                }
            }
        case .loaded:
            if entries.count > 1 {
                Section {
                    ForEach(entries) { entry in
                        WithPerceptionTracking {
                            PlaylistOrderRow(song: entry.song)
                        }
                    }
                    .onMove { offsets, destination in
                        entries.move(fromOffsets: offsets, toOffset: destination)
                    }
                }
            }
        }
    }

    private var isCreating: Bool {
        if case .create = mode { return true }
        return false
    }

    /// Whether the form puts the songs in order: a playlist of two songs or
    /// more, edited where its page does not move them.
    private var showsOrder: Bool {
        guard case let .edit(playlist, editsOrder) = mode else { return false }
        return editsOrder && playlist.songCount > 1
    }

    /// The song IDs on screen once they were read, when their order differs
    /// from the server's. Moving a song next to the same song changes nothing.
    private var changedOrder: [String]? {
        guard showsOrder, orderPhase == .loaded else { return nil }
        let songIds = entries.map(\.song.id)
        return songIds == loadedIds ? nil : songIds
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// At least two characters, as the web form requires.
    private var isNameValid: Bool {
        trimmedName.count >= 2
    }

    /// Reads the playlist's songs from the server; their order replaces the
    /// one on screen.
    private func loadOrder() async {
        guard showsOrder, case let .edit(playlist, _) = mode else { return }
        orderPhase = .loading
        do {
            let songs = try await playlists.repository.refreshedPlaylist(id: playlist.id).songs
            entries = songs.enumerated().map { PlaylistOrderEntry(position: $0.offset, song: $0.element) }
            loadedIds = songs.map(\.id)
            orderPhase = .loaded
        } catch is CancellationError {
            return
        } catch {
            orderPhase = .failed(error.localizedDescription)
        }
    }

    private func save() {
        guard !isSaving else { return }
        guard isNameValid else {
            showsValidation = true
            focusedField = .name
            return
        }
        let name = trimmedName
        let comment = self.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        let songIds = changedOrder
        focusedField = nil
        isSaving = true
        Task {
            defer { isSaving = false }
            switch mode {
            case let .create(songs):
                do {
                    try await playlists.create(
                        name: name,
                        comment: comment.isEmpty ? nil : comment,
                        isPublic: isPublic,
                        songIds: songs.map(\.id)
                    )
                    toasts.success("playlist.form.create.toast.success")
                    dismiss()
                } catch is PlaylistSettingsNotSavedError {
                    // The playlist exists; only its settings failed.
                    toasts.show(.key("playlist.form.edit.toast.error"), style: .error)
                    dismiss()
                } catch {
                    toasts.show(error: error, fallbackKey: "playlist.form.create.toast.error")
                }
            case let .edit(playlist, _):
                let fields = PlaylistFields(name: name, comment: comment, isPublic: isPublic)
                if fields != savedFields {
                    do {
                        try await playlists.update(playlist.id, name: name, comment: comment, isPublic: isPublic)
                        savedFields = fields
                    } catch {
                        toasts.show(error: error, fallbackKey: "playlist.form.edit.toast.error")
                        return
                    }
                }
                if let songIds {
                    do {
                        try await playlists.reorder(id: playlist.id, songIds: songIds)
                    } catch is PlaylistChangedError {
                        // Nothing was written; the songs are read again.
                        toasts.show(.key("playlist.form.changed"), style: .error)
                        await loadOrder()
                        return
                    } catch {
                        toasts.show(error: error, fallbackKey: "playlist.reorder.toast.error")
                        return
                    }
                }
                toasts.success("playlist.form.edit.toast.success")
                dismiss()
            }
        }
    }

    /// The album's name when every song is from one album, else the first
    /// song's title, as the web New Playlist option names it.
    static func suggestedName(for songs: [Song]) -> String {
        guard let first = songs.first else { return "" }
        if songs.count > 1, !first.album.isEmpty, songs.allSatisfy({ $0.album == first.album }) {
            return first.album
        }
        return first.title
    }
}

/// A song at its place in the playlist as it was read. A playlist can hold a
/// song more than once, so the place is part of the row's identity.
private struct PlaylistOrderEntry: Identifiable {
    let position: Int
    let song: Song

    var id: String { "\(position):\(song.id)" }
}

/// A song to move: cover, title and artist.
private struct PlaylistOrderRow: View {
    let song: Song

    var body: some View {
        WithPerceptionTracking {
            let artworkSize = AppMetrics.rowArtwork(mobileSize: 40)
            HStack(spacing: 12) {
                SongArtwork(song: song)
                    .frame(width: artworkSize, height: artworkSize)
                VStack(alignment: .leading, spacing: 2) {
                    Text(song.title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                    Text(song.artist)
                        .font(.footnote)
                        .themeForeground(.mutedForeground)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
    }
}
