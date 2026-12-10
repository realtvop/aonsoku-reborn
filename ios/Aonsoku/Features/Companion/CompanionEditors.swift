import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

private let selectedProviderAction = "provider/${{ inputs.provider }}"

/// A manual run, or a download scoped to a discovery result.
struct CompanionTriggerRequest: Identifiable {
    let id = UUID()
    var discoveryResult: CompanionDiscoveryResult?
}

/// Starts a workflow, with a form built from its inputs. On success it
/// opens the new run's page.
struct CompanionTriggerSheet: View {
    let request: CompanionTriggerRequest

    @State private var selected = ""
    @State private var text: [String: String] = [:]
    @State private var flags: [String: Bool] = [:]
    @State private var problems: [String: String] = [:]
    @State private var isStarting = false

    @Environment(CompanionStore.self) private var companion
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WithPerceptionTracking {
            AppEditorStack {
                WithPerceptionTracking {
                    content
                        .navigationTitle(t("companion.trigger.title"))
                        .appTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                WithPerceptionTracking { AppCancelButton { dismiss() } }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                WithPerceptionTracking {
                                    if isStarting {
                                        ProgressView()
                                    } else {
                                        AppSaveButton(title: t("companion.trigger.start"), action: start)
                                            .disabled(workflow?.available != true)
                                    }
                                }
                            }
                        }
                }
            }
            .interactiveDismissDisabled(isStarting)
            .task {
                await companion.loadWorkflows()
                choose()
            }
            .appOnChange(of: availableWorkflows.map(\.id)) { choose() }
            .appOnChange(of: selected) { fill() }
        }
    }

    @ViewBuilder
    private var content: some View {
        let list = availableWorkflows
        if list.isEmpty {
            Group {
                if let failure = companion.workflows.failure {
                    ErrorStateView(message: failure.message(t)) { Task { await companion.loadWorkflows() } }
                } else if companion.workflows.value == nil {
                    LoadingStateView()
                } else {
                    EmptyStateView(
                        title: t(request.discoveryResult == nil ? "companion.trigger.noWorkflows" : "companion.trigger.noMatchingWorkflows"),
                        systemImage: "flowchart"
                    )
                }
            }
            .frame(minWidth: 320, minHeight: 240)
        } else {
            ThemedForm {
                WithPerceptionTracking {
                    Section {
                        Picker(t("companion.trigger.workflow"), selection: $selected) {
                            ForEach(list, id: \.id) { workflow in
                                Text(workflow.rpcName).tag(workflow.id)
                            }
                        }
                    } footer: {
                        if let workflow, !workflow.available {
                            Text(t("companion.trigger.unavailable", ["reason": workflow.unavailableReason ?? ""]))
                                .foregroundStyle(.red)
                        } else if let description = workflow?.rpcDescription, !description.isEmpty {
                            Text(description)
                        }
                    }
                    if let workflow, !workflow.inputs.isEmpty {
                        Section {
                            ForEach(workflow.inputs, id: \.key) { input in
                                WithPerceptionTracking { field(input) }
                            }
                        }
                    }
                }
            }
            .disabled(isStarting)
        }
    }

    @ViewBuilder
    private func field(_ input: CompanionWorkflowInput) -> some View {
        let label = input.required ? "\(input.label) *" : input.label
        VStack(alignment: .leading, spacing: 4) {
            switch input.type {
            case .boolean:
                Toggle(isOn: bindingFlag(input.key)) {
                    Text(label)
                    if let description = input.rpcDescription { Text(description) }
                }
            case .select:
                Picker(label, selection: bindingText(input.key)) {
                    if !input.required { Text(verbatim: "—").tag("") }
                    ForEach(input.options, id: \.self) { Text($0).tag($0) }
                }
                .disabled(sourceLocked && input.key == "provider")
            case .number, .string:
                LabeledContent(label) {
                    TextField(label, text: bindingText(input.key), prompt: Text(input.rpcDescription ?? ""))
                        .appFormFieldLabelHidden()
                        .appAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .multilineTextAlignment(.trailing)
                        .onSubmit(start)
                }
            }
            if let problem = problems[input.key] {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var availableWorkflows: [CompanionWorkflow] {
        let all = companion.workflows.value?.workflows ?? []
        guard let result = request.discoveryResult else { return all }
        let available = all.filter { workflow in
            guard workflow.available else { return false }
            if workflow.steps.contains(where: { $0.uses == selectedProviderAction }) {
                return workflow.inputs.first { $0.key == "provider" }?.options.contains(result.provider) == true
            }
            return true
        }
        if let ids = result.downloadWorkflowIds {
            return ids.compactMap { id in available.first { $0.id == id } }
        }
        return available.filter { workflow in
            workflow.steps.contains { $0.uses == "provider/\(result.provider)" } ||
                (workflow.id == result.recommendedWorkflowId &&
                    !workflow.steps.contains { $0.uses?.hasPrefix("provider/") == true })
        }
    }

    private var workflow: CompanionWorkflow? {
        availableWorkflows.first { $0.id == selected }
    }

    private var sourceLocked: Bool {
        request.discoveryResult != nil &&
            workflow?.steps.contains { $0.uses == selectedProviderAction } == true
    }

    private func bindingText(_ key: String) -> Binding<String> {
        Binding(get: { text[key] ?? "" }, set: { text[key] = $0 })
    }

    private func bindingFlag(_ key: String) -> Binding<Bool> {
        Binding(get: { flags[key] ?? false }, set: { flags[key] = $0 })
    }

    /// The workflow the request names, else the first available one.
    private func choose() {
        let list = availableWorkflows
        guard !list.contains(where: { $0.id == selected }) else { return }
        selected = list.first { $0.id == request.discoveryResult?.recommendedWorkflowId }?.id
            ?? list.first(where: \.available)?.id
            ?? list.first?.id
            ?? ""
        fill()
    }

    /// The request's inputs, else each input's default.
    private func fill() {
        guard let workflow else { return }
        text = [:]
        flags = [:]
        problems = [:]
        var preset: [String: String] = [:]
        if let result = request.discoveryResult {
            preset["url"] = result.sourceUrl
            preset["external_id"] = result.externalId
            preset["media_type"] = result.type.rawValue
            if sourceLocked { preset["provider"] = result.provider }
        }
        for input in workflow.inputs {
            let fallback = CompanionJSON.value(input.defaultJson)
            if input.type == .boolean {
                flags[input.key] = fallback as? Bool ?? false
            } else if let value = preset[input.key] {
                text[input.key] = value
            } else if let fallback, !(fallback is NSNull) {
                text[input.key] = (fallback as? NSNumber).map { $0.stringValue } ?? "\(fallback)"
            }
        }
    }

    private func start() {
        guard let workflow, workflow.available, !isStarting else { return }
        var found: [String: String] = [:]
        var inputs: [String: Any?] = [:]
        for input in workflow.inputs {
            if input.type == .boolean {
                inputs[input.key] = flags[input.key] ?? false
                continue
            }
            let value = (text[input.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty {
                if input.required { found[input.key] = t("companion.trigger.required") }
                continue
            }
            if let pattern = input.pattern, let regex = try? NSRegularExpression(pattern: pattern),
               regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) == nil {
                found[input.key] = t("companion.trigger.invalid")
                continue
            }
            if input.type == .select, !input.options.contains(value) {
                found[input.key] = t("companion.trigger.invalid")
                continue
            }
            if input.type == .number {
                guard let number = Double(value), number.isFinite else {
                    found[input.key] = t("companion.trigger.invalid")
                    continue
                }
                inputs[input.key] = number
            } else {
                inputs[input.key] = value
            }
        }
        problems = found
        guard found.isEmpty else { return }
        isStarting = true
        Task {
            defer { isStarting = false }
            do {
                let run = try await companion.startRun(workflowId: workflow.id, inputs: inputs)
                toasts.success("companion.trigger.started")
                dismiss()
                router.navigate(to: .companionRun(id: run.id))
            } catch {
                let failure = CompanionFailure(error)
                let details = CompanionJSON.value(failure.detailsJson) as? [String: Any]
                if let fields = details?["inputs"] as? [String: String], !fields.isEmpty {
                    problems = fields
                } else {
                    toasts.show(companion: error, t)
                }
            }
        }
    }
}

/// The tags of a staged track or of a file in the music folder.
struct CompanionTags: Equatable {
    var title = ""
    var artist = ""
    var album = ""
    var albumArtist = ""
    var trackNumber = ""
    var discNumber = ""
    var year = ""
    var genre = ""
    var lyrics = ""
    var lrc = ""

    init(_ metadata: CompanionTrackMetadata, lrc: String? = nil) {
        title = metadata.title ?? ""
        artist = metadata.artist ?? ""
        album = metadata.album ?? ""
        albumArtist = metadata.albumArtist ?? ""
        trackNumber = metadata.trackNumber.map(String.init) ?? ""
        discNumber = metadata.discNumber.map(String.init) ?? ""
        year = metadata.year.map(String.init) ?? ""
        genre = metadata.genre ?? ""
        lyrics = metadata.lyrics ?? ""
        self.lrc = lrc ?? ""
    }

    /// The fields that changed, in the server's shape: a cleared field is
    /// null, a number field holds a number.
    func changes(from original: CompanionTags, includesLrc: Bool) -> [String: Any?] {
        var result: [String: Any?] = [:]
        // `updateValue` keeps a nil: a cleared field is sent as null.
        func text(_ key: String, _ path: KeyPath<CompanionTags, String>) {
            guard self[keyPath: path] != original[keyPath: path] else { return }
            let value = self[keyPath: path].trimmingCharacters(in: .whitespacesAndNewlines)
            result.updateValue(value.isEmpty ? nil : value, forKey: key)
        }
        func number(_ key: String, _ path: KeyPath<CompanionTags, String>) {
            guard self[keyPath: path] != original[keyPath: path] else { return }
            result.updateValue(Int(self[keyPath: path].trimmingCharacters(in: .whitespaces)), forKey: key)
        }
        text("title", \.title)
        text("artist", \.artist)
        text("album", \.album)
        text("albumArtist", \.albumArtist)
        number("trackNumber", \.trackNumber)
        number("discNumber", \.discNumber)
        number("year", \.year)
        text("genre", \.genre)
        if lyrics != original.lyrics { result.updateValue(lyrics.isEmpty ? nil : lyrics, forKey: "lyrics") }
        if includesLrc, lrc != original.lrc { result.updateValue(lrc.isEmpty ? nil : lrc, forKey: "lrc") }
        return result
    }

    var isValid: Bool {
        [trackNumber, discNumber, year].allSatisfy {
            let value = $0.trimmingCharacters(in: .whitespaces)
            return value.isEmpty || Int(value) != nil
        }
    }
}

/// Edits tags, or shows them while they cannot be changed. A file in the
/// music folder can also have an LRC file beside it, and its details above
/// and below the tags. `save` gets the changed fields only. Unsaved changes
/// keep the sheet from being swiped away; Cancel drops them.
struct CompanionTagEditor<Header: View, Details: View>: View {
    let title: String
    let original: CompanionTags
    let includesLrc: Bool
    let isEditable: Bool
    let save: ([String: Any?]) async throws -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let details: () -> Details

    @State private var tags: CompanionTags
    @State private var isSaving = false

    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.dismiss) private var dismiss

    init(
        title: String,
        tags: CompanionTags,
        includesLrc: Bool,
        isEditable: Bool = true,
        save: @escaping ([String: Any?]) async throws -> Void,
        @ViewBuilder header: @escaping () -> Header,
        @ViewBuilder details: @escaping () -> Details
    ) {
        self.title = title
        original = tags
        self.includesLrc = includesLrc
        self.isEditable = isEditable
        self.save = save
        self.header = header
        self.details = details
        _tags = State(initialValue: tags)
    }

    var body: some View {
        WithPerceptionTracking {
            AppEditorStack {
                WithPerceptionTracking {
                    ThemedForm {
                        WithPerceptionTracking {
                            header()
                            if isEditable {
                                fields
                            } else {
                                readOnlyFields
                            }
                            details()
                        }
                    }
                    .disabled(isSaving)
                    .navigationTitle(title)
                    .appTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            WithPerceptionTracking {
                                if isEditable {
                                    AppCancelButton { dismiss() }
                                } else {
                                    AppCloseButton { dismiss() }
                                }
                            }
                        }
                        if isEditable {
                            ToolbarItem(placement: .confirmationAction) {
                                WithPerceptionTracking {
                                    if isSaving {
                                        ProgressView()
                                    } else {
                                        AppSaveButton(title: t("companion.metadata.save"), action: submit)
                                            .disabled(tags == original || !tags.isValid)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .interactiveDismissDisabled(isSaving || tags != original)
        }
    }

    @ViewBuilder
    private var fields: some View {
        Section {
            row("companion.metadata.title", \.title)
            row("companion.metadata.artist", \.artist)
            row("companion.metadata.album", \.album)
            row("companion.metadata.albumArtist", \.albumArtist)
            row("companion.metadata.genre", \.genre)
        }
        Section {
            row("companion.metadata.trackNumber", \.trackNumber, number: true)
            row("companion.metadata.discNumber", \.discNumber, number: true)
            row("companion.metadata.year", \.year, number: true)
        } footer: {
            if !tags.isValid {
                Text(t("companion.trigger.invalid"))
                    .themeForeground(.destructive)
            }
        }
        Section(t("companion.metadata.lyrics")) {
            TextEditor(text: $tags.lyrics)
                .font(.callout)
                .frame(minHeight: 140)
        }
        if includesLrc {
            Section(t("companion.metadata.lrc")) {
                TextEditor(text: $tags.lrc)
                    .font(.callout.monospaced())
                    .frame(minHeight: 140)
            }
        }
    }

    /// The tags that have a value, and the lyrics, to read and copy.
    @ViewBuilder
    private var readOnlyFields: some View {
        let values = [
            ("companion.metadata.title", original.title),
            ("companion.metadata.artist", original.artist),
            ("companion.metadata.album", original.album),
            ("companion.metadata.albumArtist", original.albumArtist),
            ("companion.metadata.genre", original.genre),
            ("companion.metadata.trackNumber", original.trackNumber),
            ("companion.metadata.discNumber", original.discNumber),
            ("companion.metadata.year", original.year),
        ].filter { !$0.1.isEmpty }
        if !values.isEmpty {
            Section {
                ForEach(values, id: \.0) { key, value in
                    LabeledContent(t(key)) {
                        Text(value)
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        if !original.lyrics.isEmpty {
            Section(t("companion.metadata.lyrics")) {
                Text(original.lyrics)
                    .font(.callout)
                    .textSelection(.enabled)
            }
        }
        if includesLrc, !original.lrc.isEmpty {
            Section(t("companion.metadata.lrc")) {
                Text(original.lrc)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder
    private func row(_ key: String, _ path: WritableKeyPath<CompanionTags, String>, number: Bool = false) -> some View {
        LabeledContent(t(key)) {
            let field = TextField(t(key), text: $tags[dynamicMember: path])
                .appFormFieldLabelHidden()
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
            if number { field.appNumberField() } else { field }
        }
    }

    private func submit() {
        let changes = tags.changes(from: original, includesLrc: includesLrc)
        guard !changes.isEmpty else { return dismiss() }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await save(changes)
                toasts.success("companion.metadata.saved")
                dismiss()
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }
}

extension CompanionTagEditor where Header == EmptyView, Details == EmptyView {
    /// The tags alone, as a run's staged track has them.
    init(
        title: String,
        tags: CompanionTags,
        includesLrc: Bool,
        save: @escaping ([String: Any?]) async throws -> Void
    ) {
        self.init(
            title: title, tags: tags, includesLrc: includesLrc, save: save,
            header: { EmptyView() }, details: { EmptyView() }
        )
    }
}
