import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

// MARK: - Busy workflows

/// A workflow change the server refused while runs of the workflow wait or
/// run. Confirming sends it again with `force`; those runs keep the
/// definition they started with.
struct CompanionWorkflowBusyPrompt: Identifiable {
    let id = UUID()
    let runs: Int
    /// The button that sends the change again.
    let confirm: String
    let retry: @MainActor () async throws -> Void
}

extension View {
    func companionWorkflowBusyAlert(
        _ prompt: Binding<CompanionWorkflowBusyPrompt?>, toasts: ToastCenter, t: Localizer
    ) -> some View {
        let runs = prompt.wrappedValue?.runs ?? 0
        return alert(
            runs > 0 ? t("companion.workflows.inUse", count: runs) : t("companion.error.workflowBusy"),
            isPresented: Binding(get: { prompt.wrappedValue != nil }, set: { if !$0 { prompt.wrappedValue = nil } }),
            presenting: prompt.wrappedValue
        ) { pending in
            Button(pending.confirm, role: .destructive) {
                Task {
                    do { try await pending.retry() } catch { toasts.show(companion: error, t) }
                }
            }
            Button(t("generic.cancel"), role: .cancel) {}
        }
    }
}

/// Runs `task` without force; on `WORKFLOW_BUSY` asks before running it
/// again with force, under `confirm`. `handle` sees other failures first and
/// returns true when it dealt with one.
@MainActor
func companionWorkflowGuard(
    confirm: String,
    _ task: @escaping @MainActor (Bool) async throws -> Void,
    prompt: Binding<CompanionWorkflowBusyPrompt?>, toasts: ToastCenter, t: Localizer,
    handle: ((CompanionFailure) -> Bool)? = nil
) async {
    do {
        try await task(false)
    } catch {
        let failure = CompanionFailure(error)
        if failure.isCancellation || handle?(failure) == true { return }
        if let runs = failure.workflowBusyRuns {
            prompt.wrappedValue = CompanionWorkflowBusyPrompt(runs: runs, confirm: confirm) { try await task(true) }
        } else {
            toasts.show(.text(failure.message(t)), style: .error)
        }
    }
}

// MARK: - Labels

extension CompanionWorkflowSource {
    var titleKey: String {
        switch self {
        case .preset: "companion.workflows.source.preset"
        case .custom: "companion.workflows.source.custom"
        }
    }
}

extension CompanionWorkflowFile {
    /// What the list marks the file with: it cannot be loaded, another file
    /// is in effect for its id, or it replaces a preset.
    var markKey: String? {
        if error != nil { return "companion.workflows.broken" }
        if !active { return "companion.workflows.replaced" }
        if replacesPreset { return "companion.workflows.replacesPreset" }
        return nil
    }
}

/// A workflow file's source, then its mark.
struct CompanionWorkflowStatus: View {
    let file: CompanionWorkflowFile

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            HStack(spacing: 4) {
                Text(t(file.source.titleKey))
                    .themeForeground(.mutedForeground)
                if let key = file.markKey {
                    Text(verbatim: "·")
                        .themeForeground(.mutedForeground)
                    if file.error != nil {
                        Text(t(key))
                            .foregroundStyle(.red)
                    } else {
                        Text(t(key))
                            .themeForeground(.mutedForeground)
                    }
                }
            }
            .lineLimit(1)
        }
    }
}

// MARK: - Editor

/// A workflow file's YAML. A custom file is edited, checked, saved, copied
/// and deleted here; a preset is read-only, and can be copied or customized
/// into a custom file with its id.
struct CompanionWorkflowView: View {
    let source: CompanionWorkflowSource
    let file: String

    /// What the server found in some text: a problem with its line, and
    /// warnings.
    private struct Findings: Equatable {
        var error: CompanionWorkflowProblem?
        var warnings: [String]
        /// From Check, which says so when it found nothing.
        var isCheck = false
        var yaml: String
    }

    @State private var loaded: CompanionWorkflowText?
    @State private var failure: CompanionFailure?
    @State private var text = ""
    @State private var findings: Findings?
    @State private var isChecking = false
    @State private var isWorking = false
    @State private var isConfirmingDelete = false
    @State private var isConfirmingDiscard = false
    @State private var isDuplicating = false
    @State private var busy: CompanionWorkflowBusyPrompt?

    @Environment(CompanionStore.self) private var companion
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let current = self.current
            ThemedForm {
                WithPerceptionTracking {
                    if loaded != nil, let current {
                        overview(current)
                        editor
                        findingsSections
                    }
                }
            }
            .disabled(isWorking)
            .overlay {
                if loaded == nil {
                    if let failure {
                        ErrorStateView(message: failure.message(t)) { Task { await load() } }
                    } else {
                        LoadingStateView()
                    }
                }
            }
            .padListNavigationChrome(current?.displayName ?? file, displayMode: .inline)
            .padPageTitle(current?.displayName ?? file)
            .appPageToolbar {
                if isEditable {
                    ToolbarItem(placement: .appTrailing) {
                        WithPerceptionTracking { checkButton.tint(nil) }
                    }
                    ToolbarItem(placement: .appTrailing) {
                        WithPerceptionTracking { saveButton.tint(nil) }
                    }
                }
                ToolbarItem(placement: .appTrailing) {
                    WithPerceptionTracking { menu.tint(nil) }
                }
            } macItems: {
                WithPerceptionTracking {
                    HStack(spacing: 8) {
                        if isEditable {
                            checkButton
                            saveButton
                        }
                        menu
                    }
                }
            }
            .task {
                if loaded == nil { await load() }
                if companion.workflowFiles.value == nil { await companion.loadWorkflowFiles() }
            }
            .alert(
                t("companion.workflows.deleteTitle", ["name": current?.displayName ?? file]),
                isPresented: $isConfirmingDelete
            ) {
                Button(t("companion.workflows.delete"), role: .destructive, action: delete)
                Button(t("generic.cancel"), role: .cancel) {}
            }
            .alert(t("companion.workflows.unsaved"), isPresented: $isConfirmingDiscard) {
                Button(t("companion.workflows.discard"), role: .destructive, action: discard)
                Button(t("generic.cancel"), role: .cancel) {}
            }
            .sheet(isPresented: $isDuplicating) {
                CompanionWorkflowNameSheet(purpose: .duplicate(yaml: text, file: file, id: current?.id))
            }
            .companionWorkflowBusyAlert($busy, toasts: toasts, t: t)
        }
    }

    private var isEditable: Bool { source == .custom }
    private var isDirty: Bool { loaded.map { $0.yaml != text } ?? false }

    /// The file as the server's list has it now, else as it loaded.
    private var current: CompanionWorkflowFile? {
        companion.workflowFiles.value?.files.first { $0.source == source && $0.file == file } ?? loaded?.fileView
    }

    // MARK: Sections

    private func overview(_ current: CompanionWorkflowFile) -> some View {
        Section {
            LabeledContent(t("companion.workflows.file")) {
                Text(verbatim: file)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            LabeledContent(t("companion.settings.status")) {
                CompanionWorkflowStatus(file: current)
            }
        }
    }

    @ViewBuilder
    private var editor: some View {
        Section {
            if isEditable {
                AppCodeEditor(text: $text)
                    .frame(minHeight: 360)
            } else {
                Text(verbatim: text)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private var findingsSections: some View {
        if let findings {
            if let error = findings.error {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(error.message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        if let position = error.position(t) {
                            Text(position)
                                .font(.caption)
                                .themeForeground(.mutedForeground)
                        }
                    }
                }
            } else if findings.isCheck, findings.warnings.isEmpty, findings.yaml == text {
                Section {
                    Label(t("companion.workflows.valid"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }
            if !findings.warnings.isEmpty {
                Section(t("companion.workflows.warnings")) {
                    ForEach(Array(findings.warnings.enumerated()), id: \.offset) { _, warning in
                        Label(warning, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    // MARK: Toolbar

    @ViewBuilder
    private var checkButton: some View {
        if isChecking {
            ProgressView()
        } else {
            Button(t("companion.workflows.check"), systemImage: "checkmark.seal", action: check)
                .disabled(loaded == nil || isWorking)
        }
    }

    @ViewBuilder
    private var saveButton: some View {
        if isWorking {
            ProgressView()
        } else {
            Button(t("companion.workflows.save"), action: save)
                .disabled(!isDirty)
        }
    }

    private var menu: some View {
        Menu {
            if source == .preset {
                Button(t("companion.workflows.customize"), systemImage: "pencil", action: customize)
            }
            Button(t("companion.workflows.duplicate"), systemImage: "plus.square.on.square") {
                isDuplicating = true
            }
            if isEditable {
                if isDirty {
                    Button(t("companion.workflows.discard"), systemImage: "arrow.uturn.backward") {
                        isConfirmingDiscard = true
                    }
                }
                Divider()
                Button(t("companion.workflows.delete"), systemImage: "trash", role: .destructive) {
                    isConfirmingDelete = true
                }
            }
        } label: {
            Label(t("companion.plugins.more"), systemImage: "ellipsis.circle")
        }
        .disabled(loaded == nil || isWorking)
    }

    // MARK: Actions

    private func load() async {
        failure = nil
        do {
            let loaded = try await companion.workflowFile(source: source, file: file)
            self.loaded = loaded
            text = loaded.yaml
            findings = Findings(error: loaded.error, warnings: loaded.warnings, yaml: loaded.yaml)
        } catch {
            let failure = CompanionFailure(error)
            if !failure.isCancellation { self.failure = failure }
        }
    }

    private func check() {
        let yaml = text
        isChecking = true
        Task {
            defer { isChecking = false }
            do {
                let result = try await companion.validateWorkflow(yaml: yaml, file: file)
                findings = Findings(error: result.error, warnings: result.warnings, isCheck: true, yaml: yaml)
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }

    private func save() {
        guard loaded != nil, !isWorking else { return }
        let yaml = text
        isWorking = true
        Task {
            await companionWorkflowGuard(confirm: t("companion.workflows.save"), { force in
                isWorking = true
                defer { isWorking = false }
                let saved = try await companion.saveWorkflow(file: file, yaml: yaml, force: force)
                loaded = saved
                if text == yaml { text = saved.yaml }
                findings = Findings(error: saved.error, warnings: saved.warnings, yaml: saved.yaml)
                toasts.success("companion.workflows.saved")
            }, prompt: $busy, toasts: toasts, t: t) { failure in
                guard let problem = failure.workflowProblem else { return false }
                findings = Findings(error: problem, warnings: [], yaml: yaml)
                toasts.show(.text(failure.message(t)), style: .error)
                return true
            }
        }
    }

    private func discard() {
        guard let loaded else { return }
        text = loaded.yaml
        findings = Findings(error: loaded.error, warnings: loaded.warnings, yaml: loaded.yaml)
    }

    private func delete() {
        isWorking = true
        Task {
            await companionWorkflowGuard(confirm: t("companion.workflows.deleteAnyway"), { force in
                isWorking = true
                defer { isWorking = false }
                _ = try await companion.deleteWorkflow(file: file, force: force)
                toasts.success("companion.workflows.deleted")
                close()
            }, prompt: $busy, toasts: toasts, t: t)
        }
    }

    /// Opens the preset's custom copy: the custom file in effect for its id,
    /// or one with its name, else a new one with its text under its name.
    private func customize() {
        guard let loaded else { return }
        let files = companion.workflowFiles.value?.files ?? []
        let existing = files.first { $0.source == .custom && $0.active && $0.id != nil && $0.id == loaded.id }
            ?? files.first { $0.source == .custom && $0.file.lowercased() == file.lowercased() }
        if let existing {
            router.navigate(to: .companionWorkflow(source: .custom, file: existing.file))
            return
        }
        let yaml = loaded.yaml
        isWorking = true
        Task {
            await companionWorkflowGuard(confirm: t("companion.workflows.save"), { force in
                isWorking = true
                defer { isWorking = false }
                let saved = try await companion.saveWorkflow(file: file, yaml: yaml, force: force)
                toasts.success("companion.workflows.saved")
                router.navigate(to: .companionWorkflow(source: .custom, file: saved.file))
            }, prompt: $busy, toasts: toasts, t: t)
        }
    }

    /// Leaves the page wherever it is open, and Forward no longer reaches it.
    private func close() {
        router.dismissRoutes { $0 == .companionWorkflow(source: source, file: file) }
    }
}

// MARK: - New file

/// Asks the name of a new custom file, and for a copy its workflow id, then
/// saves it and opens it.
struct CompanionWorkflowNameSheet: View {
    enum Purpose {
        /// A small workflow to start from.
        case new
        /// A copy of `yaml`, from `file`, under a new id.
        case duplicate(yaml: String, file: String, id: String?)
    }

    let purpose: Purpose

    @State private var fileName = ""
    @State private var workflowId = ""
    @State private var didPrefill = false
    @State private var isSaving = false
    @State private var busy: CompanionWorkflowBusyPrompt?

    @Environment(CompanionStore.self) private var companion
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WithPerceptionTracking {
            AppEditorStack {
                WithPerceptionTracking {
                    ThemedForm {
                        WithPerceptionTracking {
                            Section {
                                TextField(
                                    t("companion.workflows.file"), text: $fileName,
                                    prompt: Text(verbatim: "workflow.yml")
                                )
                                .appAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .appFormFieldLabelHidden()
                                .onSubmit(save)
                            } header: {
                                Text(t("companion.workflows.file"))
                            } footer: {
                                if let fileProblem {
                                    Text(fileProblem)
                                        .foregroundStyle(.red)
                                }
                            }
                            if isDuplicate {
                                Section {
                                    TextField(t("native.companion.workflowId"), text: $workflowId)
                                        .appAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .appFormFieldLabelHidden()
                                        .onSubmit(save)
                                } header: {
                                    Text(t("native.companion.workflowId"))
                                }
                            }
                        }
                    }
                    .disabled(isSaving)
                    .navigationTitle(isDuplicate ? t("companion.workflows.duplicate") : t("companion.workflows.new"))
                    .appTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            WithPerceptionTracking { AppCancelButton { dismiss() } }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            WithPerceptionTracking {
                                if isSaving {
                                    ProgressView()
                                } else {
                                    AppSaveButton(title: t("companion.workflows.save"), action: save)
                                        .disabled(!canSave)
                                }
                            }
                        }
                    }
                }
            }
            .interactiveDismissDisabled(isSaving)
            .task {
                if companion.workflowFiles.value == nil { await companion.loadWorkflowFiles() }
                prefill()
            }
            .companionWorkflowBusyAlert($busy, toasts: toasts, t: t)
        }
    }

    private var isDuplicate: Bool {
        if case .duplicate = purpose { return true }
        return false
    }

    private var name: String { fileName.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var id: String { workflowId.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var files: [CompanionWorkflowFile] { companion.workflowFiles.value?.files ?? [] }

    /// A custom file with this name, in any case: the server would replace
    /// the one and refuse the other.
    private func isTaken(_ name: String) -> Bool {
        files.contains { $0.source == .custom && $0.file.lowercased() == name.lowercased() }
    }

    private var takenIds: Set<String> { Set(files.compactMap(\.id)) }

    private var fileProblem: String? {
        guard !name.isEmpty else { return nil }
        if !CompanionWorkflowYAML.isValidNewFileName(name) { return t("companion.workflows.fileInvalid") }
        if isTaken(name) { return t("native.companion.workflowFileTaken") }
        return nil
    }

    private var canSave: Bool {
        !name.isEmpty && fileProblem == nil && (!isDuplicate || !id.isEmpty) && !isSaving
    }

    /// A copy starts as `<name>-copy` with `<id>-copy`, numbered when taken.
    private func prefill() {
        guard !didPrefill, case let .duplicate(_, file, id) = purpose else { return }
        didPrefill = true
        let fileExtension = CompanionWorkflowYAML.fileExtension(of: file)
        let stem = CompanionWorkflowYAML.fileStem(from: CompanionWorkflowYAML.stem(of: file))
        fileName = CompanionWorkflowYAML.unique("\(stem)-copy") { isTaken($0 + fileExtension) } + fileExtension
        let ids = takenIds
        let base = id ?? CompanionWorkflowYAML.id(fromFileName: file)
        workflowId = CompanionWorkflowYAML.unique("\(base)-copy") { ids.contains($0) }
    }

    private func save() {
        guard canSave else { return }
        let file = name
        let yaml: String
        switch purpose {
        case .new:
            let ids = takenIds
            let id = CompanionWorkflowYAML.unique(CompanionWorkflowYAML.id(fromFileName: file)) { ids.contains($0) }
            yaml = CompanionWorkflowYAML.template(
                id: id, name: CompanionWorkflowYAML.stem(of: file),
                stepTypes: companion.workflowFiles.value?.stepTypes ?? []
            )
        case let .duplicate(source, _, _):
            yaml = CompanionWorkflowYAML.replacingId(in: source, with: id)
        }
        isSaving = true
        Task {
            await companionWorkflowGuard(confirm: t("companion.workflows.save"), { force in
                isSaving = true
                defer { isSaving = false }
                let saved = try await companion.saveWorkflow(file: file, yaml: yaml, force: force)
                toasts.success("companion.workflows.saved")
                dismiss()
                router.navigate(to: .companionWorkflow(source: .custom, file: saved.file))
            }, prompt: $busy, toasts: toasts, t: t)
        }
    }
}
