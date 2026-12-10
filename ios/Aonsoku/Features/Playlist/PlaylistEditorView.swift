import AonsokuKit
import Perception
import SwiftUI

/// Creates a playlist, with the songs it was started from, or edits a
/// playlist's name, description and visibility.
struct PlaylistEditorView: View {
    enum Mode {
        case create(songs: [Song])
        case edit(Playlist)
    }

    let mode: Mode

    @State private var name: String
    @State private var comment: String
    @State private var isPublic: Bool
    @State private var isSaving = false
    /// Validation shows once the name was edited or saving was attempted.
    @State private var showsValidation = false
    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case name
        case comment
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
        case let .edit(playlist):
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
                        }
                    }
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
            .interactiveDismissDisabled(isSaving)
            .onAppear {
                if isCreating {
                    focusedField = .name
                }
            }
        }
    }

    private var isCreating: Bool {
        if case .create = mode { return true }
        return false
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// At least two characters, as the web form requires.
    private var isNameValid: Bool {
        trimmedName.count >= 2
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
            case let .edit(playlist):
                do {
                    try await playlists.update(playlist.id, name: name, comment: comment, isPublic: isPublic)
                    toasts.success("playlist.form.edit.toast.success")
                    dismiss()
                } catch {
                    toasts.show(error: error, fallbackKey: "playlist.form.edit.toast.error")
                }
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
