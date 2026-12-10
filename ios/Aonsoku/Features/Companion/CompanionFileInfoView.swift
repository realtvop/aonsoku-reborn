import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

/// Loads a file's tags, lyrics and LRC file, then edits them.
struct CompanionFileInfoSheet: View {
    let entry: CompanionLibraryEntry
    let canEditTags: Bool
    let play: (CompanionLibraryEntry) -> Void
    /// Called once the tags are saved.
    let saved: () -> Void

    @State private var metadata: CompanionFileMetadata?

    @Environment(CompanionStore.self) private var companion
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WithPerceptionTracking {
            if let metadata {
                CompanionTagEditor(title: entry.rpcName, tags: Self.tags(metadata), includesLrc: true) { changes in
                    _ = try await companion.updateFile(entry.path, changes: Self.payload(changes))
                    saved()
                }
            } else {
                LoadingStateView()
                    .frame(minWidth: 320, minHeight: 240)
                    .task {
                        do {
                            metadata = try await companion.fileMetadata(entry.path)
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
