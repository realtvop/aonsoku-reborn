import AonsokuKit
import Perception
import SwiftUI

/// Rearranges a playlist's songs by dragging them. The songs are read from
/// the server when it opens, and Save writes the new order in one request.
struct PlaylistOrderEditorView: View {
    let playlist: Playlist

    @State private var entries: [PlaylistOrderEntry] = []
    /// The song IDs in the order they were read in.
    @State private var loadedIds: [String] = []
    @State private var phase: LoadPhase = .idle
    @State private var isSaving = false

    @Environment(PlaylistsStore.self) private var playlists
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WithPerceptionTracking {
            AppEditorStack {
                WithPerceptionTracking {
                    ThemedList {
                        WithPerceptionTracking {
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
                    .appAlwaysEditing()
                    .disabled(isSaving)
                    .overlay {
                        WithPerceptionTracking {
                            if entries.isEmpty {
                                switch phase {
                                case .idle, .loading:
                                    LoadingStateView()
                                case let .failed(message):
                                    ErrorStateView(message: message) {
                                        Task { await load() }
                                    }
                                case .loaded:
                                    EmptyView()
                                }
                            }
                        }
                    }
                    .navigationTitle(t("options.playlist.reorder"))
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
                                    AppSaveButton(title: t("playlist.reorder.save"), action: save)
                                        .disabled(!hasChanges)
                                }
                            }
                        }
                    }
                }
            }
            .appResizableSheet()
            .interactiveDismissDisabled(isSaving || hasChanges)
            .task {
                await load()
            }
        }
    }

    /// Moving a song next to the same song changes nothing.
    private var hasChanges: Bool {
        entries.map(\.song.id) != loadedIds
    }

    private func load() async {
        phase = .loading
        do {
            let songs = try await playlists.repository.serverPlaylist(id: playlist.id).songs
            entries = songs.enumerated().map { PlaylistOrderEntry(position: $0.offset, song: $0.element) }
            loadedIds = songs.map(\.id)
            phase = .loaded
        } catch is CancellationError {
            return
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func save() {
        guard !isSaving, hasChanges else { return }
        let songIds = entries.map(\.song.id)
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await playlists.reorder(id: playlist.id, songIds: songIds)
                toasts.success("playlist.reorder.toast.success")
                dismiss()
            } catch is PlaylistOrderChangedError {
                toasts.show(.key("playlist.form.changed"), style: .error)
                await load()
            } catch {
                toasts.show(error: error, fallbackKey: "playlist.reorder.toast.error")
            }
        }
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
