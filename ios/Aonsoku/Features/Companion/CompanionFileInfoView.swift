import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

/// A file's details: its cover or icon, name and format, Play for audio,
/// its tags with the lyrics and the LRC file beside it (editable unless the
/// music folder is read-only), and what the server says about the file.
/// Any other file shows its name, size, date and folder.
struct CompanionFileInfoSheet: View {
    let entry: CompanionLibraryEntry
    let canEditTags: Bool
    let play: (CompanionLibraryEntry) -> Void
    /// Called once the tags are saved.
    let saved: () -> Void

    @State private var metadata: CompanionFileMetadata?
    @State private var failure: CompanionFailure?

    @Environment(CompanionStore.self) private var companion
    @Environment(Localizer.self) private var t
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WithPerceptionTracking {
            Group {
                if let metadata {
                    CompanionTagEditor(
                        title: t(canEditTags ? "companion.runs.editMetadata" : "options.info"),
                        tags: Self.tags(metadata),
                        includesLrc: true,
                        isEditable: canEditTags
                    ) { changes in
                        _ = try await companion.updateFile(entry.path, changes: Self.payload(changes))
                        saved()
                    } header: {
                        CompanionFileInfoHeader(entry: entry, metadata: metadata, play: play)
                    } details: {
                        CompanionFileDetails(entry: entry, info: metadata.info)
                    }
                } else {
                    plain
                }
            }
            .frame(minWidth: 320, idealWidth: 480, minHeight: 400, idealHeight: 640)
            .task { await load() }
        }
    }

    /// The details without tags: of a file that is not audio, while the
    /// tags load, or once they could not be read.
    private var plain: some View {
        AppEditorStack {
            WithPerceptionTracking {
                ThemedForm {
                    WithPerceptionTracking {
                        CompanionFileInfoHeader(entry: entry, metadata: nil, play: play)
                        if CompanionFileKind(entry) == .audio {
                            Section {
                                if let failure {
                                    Label(failure.message(t), systemImage: "exclamationmark.triangle")
                                        .font(.callout)
                                        .themeForeground(.mutedForeground)
                                    Button(t("native.generic.retry")) { Task { await load() } }
                                } else {
                                    HStack {
                                        Spacer()
                                        ProgressView()
                                        Spacer()
                                    }
                                    .frame(minHeight: AppMetrics.rowHeight)
                                }
                            }
                        }
                        CompanionFileDetails(entry: entry, info: nil)
                    }
                }
                .navigationTitle(t("options.info"))
                .appTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        WithPerceptionTracking { AppCloseButton { dismiss() } }
                    }
                }
            }
        }
    }

    /// Reads the file's tags afresh, for the editor needs its lyrics and LRC
    /// file as they are now.
    private func load() async {
        guard CompanionFileKind(entry) == .audio, metadata == nil else { return }
        failure = nil
        do {
            metadata = try await companion.fileMetadata(entry.path)
        } catch {
            let failure = CompanionFailure(error)
            if !failure.isCancellation { self.failure = failure }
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

/// The top of a file's details: its cover or icon, its name, its format and,
/// for audio, Play (or Pause while it plays).
private struct CompanionFileInfoHeader: View {
    let entry: CompanionLibraryEntry
    let metadata: CompanionFileMetadata?
    let play: (CompanionLibraryEntry) -> Void

    @Environment(PlayerStore.self) private var player
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let kind = CompanionFileKind(entry)
            let isCurrent = kind == .audio && player.currentSong?.id == entry.previewSongId
            let isPlaying = isCurrent && player.isPlaying
            Section {
                HStack(alignment: .center, spacing: 16) {
                    CompanionFileIcon(
                        kind: kind,
                        coverPath: metadata?.hasCover == true ? metadata?.coverUrl : nil,
                        isCurrent: isCurrent,
                        side: 88
                    )
                    .shadow(color: .black.opacity(kind == .folder ? 0 : 0.12), radius: 6, y: 2)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.rpcName)
                            .font(.headline)
                            .lineLimit(3)
                            .textSelection(.enabled)
                        if let format {
                            Text(format)
                                .font(.subheadline)
                                .themeForeground(.mutedForeground)
                                .lineLimit(1)
                        }
                        if kind == .audio {
                            Button {
                                play(entry)
                            } label: {
                                Label(
                                    t(isPlaying ? "player.tooltips.pause" : "options.play"),
                                    systemImage: isPlaying ? "pause.fill" : "play.fill"
                                )
                                .font(.subheadline.weight(.semibold))
                            }
                            .appGlassButtonStyle(prominent: true)
                            .controlSize(.small)
                            .padding(.top, 2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 4)
                .listRowBackground(Color.clear)
            }
        }
    }

    /// "FLAC · 24-bit/96 kHz" or "MP3 · 320 kbps", with the length.
    private var format: String? {
        guard let info = metadata?.info else {
            return entry.sizeBytes.map(\.fileSize)
        }
        var parts: [String] = []
        if let codec = info.codec, !codec.isEmpty { parts.append(codec.uppercased()) }
        if let depth = info.bitsPerSample, depth > 0, let rate = info.sampleRateHz, rate > 0 {
            parts.append("\(Int(depth))-bit/\(Formatters.kilohertz(Int(rate))) kHz")
        } else if let bitrate = info.bitrateKbps, bitrate > 0 {
            parts.append("\(Int(bitrate.rounded())) kbps")
        }
        if let duration = info.durationSec, duration > 0 { parts.append(Formatters.clock(duration)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// What the server says about a file: its size, date and folder, and for
/// audio its length and format.
private struct CompanionFileDetails: View {
    let entry: CompanionLibraryEntry
    let info: CompanionAudioInfo?

    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale

    var body: some View {
        WithPerceptionTracking {
            Section {
                if let size = entry.sizeBytes {
                    LabeledContent(t("table.columns.size"), value: Formatters.bytes(size, locale: locale))
                }
                if let date = CompanionDates.parse(entry.modifiedAt) {
                    LabeledContent(t("native.companion.files.modified"), value: Formatters.dateTime(date, locale: locale))
                }
                if let info {
                    if let duration = info.durationSec, duration > 0 {
                        LabeledContent(t("table.columns.duration"), value: Formatters.clock(duration))
                    }
                    if let codec = info.codec, !codec.isEmpty {
                        LabeledContent(t("table.columns.codec"), value: codec.uppercased())
                    }
                    if let bitrate = info.bitrateKbps, bitrate > 0 {
                        LabeledContent(t("table.columns.bitrate"), value: "\(Int(bitrate.rounded())) kbps")
                    }
                    if let rate = info.sampleRateHz, rate > 0 {
                        LabeledContent(t("table.columns.samplingRate"), value: "\(Formatters.kilohertz(Int(rate))) kHz")
                    }
                    if let depth = info.bitsPerSample, depth > 0 {
                        LabeledContent(t("table.columns.bitDepth"), value: "\(Int(depth))-bit")
                    }
                    if let channels = info.channels, channels > 0 {
                        LabeledContent(t("table.columns.channelCount"), value: String(Int(channels)))
                    }
                }
                LabeledContent(t("table.columns.path")) {
                    Text(entry.path)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
            }
        }
    }
}
