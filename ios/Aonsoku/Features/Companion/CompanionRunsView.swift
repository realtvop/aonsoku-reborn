import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

/// The workflow runs on the Companion Server, newest first.
struct CompanionRunsView: View {
    @State private var trigger: CompanionTriggerRequest?

    @Environment(CompanionStore.self) private var companion
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            AppList {
                ForEach(companion.runs.value ?? [], id: \.id) { run in
                    WithPerceptionTracking {
                        AppNavigationLink(route: .companionRun(id: run.id)) {
                            CompanionRunRow(run: run)
                                .appRowLinkLabel()
                        }
                        .themedRow(plain: true)
                    }
                }
                if companion.runsCursor != nil {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .themedRow(plain: true)
                    .task { await companion.loadMoreRuns() }
                }
            }
            .listStyle(.plain)
            .loadStates(companion.runs.phase(t), isEmpty: companion.runs.value?.isEmpty ?? true) {
                Task { await companion.loadRuns() }
            } empty: {
                EmptyStateView(title: t("companion.runs.empty"), systemImage: "flowchart") {
                    Button(t("companion.runs.new")) { trigger = .init() }
                        .appGlassButtonStyle(prominent: true)
                }
            }
            .appPageAction {
                WithPerceptionTracking {
                    if companion.capabilities?.modules.workflow.enabled == true {
                        Button(t("companion.runs.new"), systemImage: "plus") { trigger = .init() }
                    }
                }
            }
            .appRefreshable { await companion.loadRuns() }
            .task { await companion.loadRuns() }
            .sheet(item: $trigger) { request in
                CompanionTriggerSheet(request: request)
            }
        }
    }
}

private struct CompanionRunRow: View {
    let run: CompanionRun

    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale

    var body: some View {
        WithPerceptionTracking {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(run.displayTitle)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    CompanionRunStatusBadge(status: run.status)
                }
                HStack(spacing: 6) {
                    Text(run.workflowName)
                    if !run.artifacts.isEmpty {
                        Text(t("companion.runs.artifacts", count: run.artifacts.count))
                    }
                    Spacer(minLength: 0)
                    if let time = run.createdAt.companionRelativeTime(locale) { Text(time) }
                }
                .font(.caption)
                .themeForeground(.mutedForeground)
                .lineLimit(1)
                if run.status.isActive, let progress = run.progress {
                    ProgressView(value: progress)
                        .controlSize(.small)
                }
                if let error = run.error {
                    Text(error.message)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 4)
        }
    }
}

/// One run: its steps, the tracks it staged for review, and its output,
/// kept current while the page is open.
struct CompanionRunView: View {
    let runId: String

    @State private var selected: Set<String> = []
    @State private var seen: Set<String> = []
    @State private var onDuplicate = CompanionDuplicatePolicy.skip
    @State private var isImporting = false
    @State private var isConfirmingDelete = false
    @State private var editing: CompanionSheet<CompanionArtifact>?
    /// Bumped to watch the run again, after a retry restarts it.
    @State private var followGeneration = 0

    @Environment(CompanionStore.self) private var companion
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale

    var body: some View {
        WithPerceptionTracking {
            let run = companion.liveRuns[runId]
            ThemedList {
                if let run {
                    summary(run)
                    steps(run)
                    artifacts(run)
                    logs
                }
            }
            .overlay {
                if run == nil {
                    if let failure = companion.runFailures[runId] {
                        ErrorStateView(message: failure.message(t)) { followGeneration += 1 }
                    } else {
                        LoadingStateView()
                    }
                }
            }
            .padListNavigationChrome(run?.workflowName ?? t("companion.tabs.runs"), displayMode: .inline)
            .appPageAction {
                WithPerceptionTracking { actions }
            }
            .task(id: followGeneration) { await companion.follow(runId: runId) }
            .appOnChange(of: staged.map(\.id), initial: true) { keepSelection() }
            .alert(t("companion.runs.deleteTitle"), isPresented: $isConfirmingDelete) {
                Button(t("companion.runs.delete"), role: .destructive, action: delete)
                Button(t("generic.cancel"), role: .cancel) {}
            } message: {
                Text(t("companion.runs.deleteDescription"))
            }
            .sheet(item: $editing) { sheet in
                let artifact = sheet.value
                CompanionTagEditor(
                    title: t("companion.runs.editMetadata"), tags: CompanionTags(artifact.metadata), includesLrc: false
                ) { changes in
                    try await companion.updateArtifact(runId: runId, artifactId: artifact.id, metadata: changes)
                }
            }
        }
    }

    // MARK: Sections

    private func summary(_ run: CompanionRun) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text(run.workflowName)
                        .font(.headline)
                    CompanionRunStatusBadge(status: run.status)
                    if run.status.isActive {
                        ProgressView().controlSize(.small)
                    }
                }
                Text(dateLine(run))
                    .font(.caption)
                    .themeForeground(.mutedForeground)
                if let error = run.error {
                    Label(error.message, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func steps(_ run: CompanionRun) -> some View {
        Section(t("companion.runs.steps")) {
            ForEach(run.steps, id: \.id) { step in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: step.status.symbol)
                            .foregroundStyle(step.status.tint)
                            .frame(width: 18)
                        Text(step.rpcName)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(t("companion.runs.stepStatus.\(step.status.rawValue)"))
                            .font(.caption)
                            .themeForeground(.mutedForeground)
                    }
                    if step.status == .running, let progress = step.progress {
                        ProgressView(value: min(max(progress, 0), 100), total: 100)
                            .padding(.leading, 26)
                    }
                    if step.status == .failed, let error = step.error {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .padding(.leading, 26)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func artifacts(_ run: CompanionRun) -> some View {
        let reviewable = run.status == .awaitingReview
        Section {
            if run.artifacts.isEmpty {
                Text(t("companion.runs.noArtifacts"))
                    .themeForeground(.mutedForeground)
            }
            if reviewable, staged.count > 1 {
                Toggle(t("companion.runs.selectAll"), isOn: Binding(
                    get: { selected.count == staged.count },
                    set: { selected = $0 ? Set(staged.map(\.id)) : [] }
                ))
            }
            let previews = previewList(run)
            ForEach(run.artifacts, id: \.id) { artifact in
                WithPerceptionTracking {
                    CompanionArtifactRow(
                        artifact: artifact,
                        previews: previews,
                        isSelectable: reviewable && artifact.committedPath == nil,
                        isSelected: Binding(
                            get: { selected.contains(artifact.id) },
                            set: { isOn in
                                if isOn { selected.insert(artifact.id) } else { selected.remove(artifact.id) }
                            }
                        ),
                        edit: reviewable && artifact.committedPath == nil ? { editing = .init(artifact) } : nil
                    )
                }
            }
            if run.canCommit {
                Picker(t("companion.runs.onDuplicate"), selection: $onDuplicate) {
                    ForEach([CompanionDuplicatePolicy.skip, .rename, .overwrite], id: \.self) { policy in
                        Text(t("companion.runs.duplicate.\(policy.rawValue)")).tag(policy)
                    }
                }
                Button {
                    commit()
                } label: {
                    HStack {
                        Text(t("companion.runs.importSelected", count: selected.count))
                        if isImporting {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(selected.isEmpty || isImporting)
            }
        } header: {
            Text(t("companion.runs.staged"))
        }
    }

    private var logs: some View {
        Section(t("companion.runs.logs")) {
            let lines = companion.runLogs[runId] ?? []
            if lines.isEmpty {
                Text(t("companion.runs.noLogs"))
                    .themeForeground(.mutedForeground)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(lines) { line in
                                (Text(verbatim: "[\(line.stepId)] ").foregroundColor(.secondary)
                                    + Text(verbatim: line.line))
                                    .foregroundStyle(line.isError ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                                    .font(.caption2.monospaced())
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(line.id)
                            }
                        }
                    }
                    .frame(height: 260)
                    .appOnChange(of: lines.last?.id) { _, last in
                        if let last { proxy.scrollTo(last, anchor: .bottom) }
                    }
                    .onAppear { if let last = lines.last?.id { proxy.scrollTo(last, anchor: .bottom) } }
                }
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        if let run = companion.liveRuns[runId] {
            Menu {
                if run.status.canCancel {
                    Button(t("companion.runs.cancel"), systemImage: "stop.circle") { act { try await companion.cancelRun(runId) } }
                }
                if run.status.canRetry {
                    Button(t("companion.runs.retry"), systemImage: "arrow.counterclockwise") {
                        act {
                            try await companion.retryRun(runId)
                            followGeneration += 1
                        }
                    }
                }
                Divider()
                Button(t("companion.runs.delete"), systemImage: "trash", role: .destructive) {
                    isConfirmingDelete = true
                }
            } label: {
                Label(t("companion.plugins.more"), systemImage: "ellipsis.circle")
            }
        }
    }

    // MARK: Actions

    private var staged: [CompanionArtifact] {
        (companion.liveRuns[runId]?.artifacts ?? []).filter { $0.committedPath == nil }
    }

    /// The run's tracks, which the main player plays as its queue under the
    /// workflow's name.
    private func previewList(_ run: CompanionRun) -> CompanionPreviewList {
        let name = run.workflowName.trimmingCharacters(in: .whitespacesAndNewlines)
        return CompanionPreviewList(
            songs: run.artifacts.map(\.previewSong),
            sourceName: name.isEmpty ? t("companion.title") : name
        )
    }

    /// New staged tracks start selected; tracks already seen keep the choice.
    private func keepSelection() {
        let ids = staged.map(\.id)
        let fresh = ids.filter { !seen.contains($0) }
        seen.formUnion(fresh)
        selected = selected.intersection(ids).union(fresh)
    }

    private func dateLine(_ run: CompanionRun) -> String {
        var parts: [String] = []
        if let date = CompanionDates.parse(run.createdAt) {
            parts.append(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)))
        }
        if run.status != .expired, let expires = run.expiresAt?.companionRelativeTime(locale) {
            parts.append(t("companion.runs.expires", ["time": expires]))
        }
        return parts.joined(separator: " · ")
    }

    private func act(_ action: @escaping () async throws -> Void) {
        Task {
            do { try await action() } catch { toasts.show(companion: error, t) }
        }
    }

    private func delete() {
        act {
            try await companion.deleteRun(runId)
            router.dismissRoutes { route in
                if case let .companionRun(id) = route { return id == runId }
                return false
            }
        }
    }

    private func commit() {
        let ids = staged.map(\.id).filter(selected.contains)
        guard !ids.isEmpty else { return }
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let result = try await companion.commitRun(
                    runId, artifactIds: ids.count == staged.count ? nil : ids, onDuplicate: onDuplicate
                )
                let parts = [
                    t("companion.runs.imported", count: result.imported.count),
                    result.skipped.isEmpty ? nil : t("companion.runs.skipped", count: result.skipped.count),
                    result.scanTriggered ? t("companion.runs.scanScheduled") : nil,
                ].compactMap { $0 }
                toasts.show(.text(parts.joined(separator: " · ")), style: .success)
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }
}

private extension CompanionStepStatus {
    var symbol: String {
        switch self {
        case .pending: "circle"
        case .running: "arrow.triangle.2.circlepath"
        case .succeeded: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .skipped: "minus.circle"
        case .cancelled: "stop.circle"
        }
    }

    var tint: Color {
        switch self {
        case .succeeded: .green
        case .failed: .red
        case .running: .orange
        case .pending, .skipped, .cancelled: .secondary
        }
    }
}

/// A staged track: a checkbox while it waits for review, its art, names and
/// format, a preview, and where it went or which file it matches.
private struct CompanionArtifactRow: View {
    let artifact: CompanionArtifact
    let previews: CompanionPreviewList
    let isSelectable: Bool
    @Binding var isSelected: Bool
    let edit: (() -> Void)?

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 12) {
                if isSelectable {
                    Button {
                        isSelected.toggle()
                    } label: {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(artifact.metadata.title ?? artifact.filename)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
                CompanionArtwork(path: artifact.artworkUrl, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(artifact.metadata.title ?? artifact.filename)
                        .lineLimit(1)
                    if let subtitle = artifact.metadata.subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .themeForeground(.mutedForeground)
                            .lineLimit(1)
                    }
                    Text(format)
                        .font(.caption)
                        .themeForeground(.mutedForeground)
                        .lineLimit(1)
                    if let path = artifact.committedPath {
                        Text(t("companion.runs.committedTo", ["path": path]))
                            .font(.caption)
                            .foregroundStyle(.green)
                            .lineLimit(1)
                    } else if let match = artifact.inLibraryMatch {
                        Text(t("companion.runs.exists", ["path": match.relativePath]))
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                CompanionPreviewButton(song: artifact.previewSong, list: previews)
                if let edit {
                    Button(action: edit) {
                        Image(systemName: "pencil")
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(t("companion.runs.editMetadata"))
                }
            }
            .contextMenu {
                if let edit {
                    Button(t("companion.runs.editMetadata"), systemImage: "pencil", action: edit)
                }
            }
        }
    }

    private var format: String {
        var parts: [String] = []
        if let codec = artifact.codec { parts.append(codec.uppercased()) }
        if let bitrate = artifact.bitrateKbps { parts.append("\(Int(bitrate.rounded())) kbps") }
        if let duration = artifact.durationSec { parts.append(Formatters.clock(duration)) }
        parts.append(artifact.sizeBytes.fileSize)
        return parts.joined(separator: " · ")
    }
}

private extension CompanionArtifact {
    /// The track as a preview song; its stream stays playable after import.
    var previewSong: Song {
        CompanionPreviewSong.song(
            mediaPath: streamUrl, title: metadata.title ?? filename, artist: metadata.artist,
            album: metadata.album, duration: durationSec, artworkPath: artworkUrl
        )
    }
}
