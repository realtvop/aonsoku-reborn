import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Busy plugins

/// A plugin change the server refused while the plugin downloads for runs.
/// Confirming retries it with `force`, which stops those downloads.
struct CompanionBusyPrompt: Identifiable {
    let id = UUID()
    let runs: [CompanionPluginBusyRunsItem]
    let retry: @MainActor () async throws -> Void
}

extension View {
    func companionBusyAlert(_ prompt: Binding<CompanionBusyPrompt?>, toasts: ToastCenter, t: Localizer) -> some View {
        alert(
            t("companion.plugins.busyTitle"),
            isPresented: Binding(get: { prompt.wrappedValue != nil }, set: { if !$0 { prompt.wrappedValue = nil } }),
            presenting: prompt.wrappedValue
        ) { pending in
            Button(t("companion.plugins.busyForce"), role: .destructive) {
                Task {
                    do { try await pending.retry() } catch { toasts.show(companion: error, t) }
                }
            }
            Button(t("companion.plugins.busyWait"), role: .cancel) {}
        } message: { pending in
            Text(([t.t("companion.plugins.busyDescription", count: pending.runs.count)] + pending.runs.map(\.workflowName))
                .joined(separator: "\n"))
        }
    }
}

/// Runs `task` without force; on `PLUGIN_BUSY` asks before running it again
/// with force. `handle` sees other failures first and returns true when it
/// dealt with one. True when the task succeeded on the first try.
@MainActor
@discardableResult
func companionGuard(
    _ task: @escaping @MainActor (Bool) async throws -> Void,
    prompt: Binding<CompanionBusyPrompt?>, toasts: ToastCenter, t: Localizer,
    handle: ((CompanionFailure) -> Bool)? = nil
) async -> Bool {
    do {
        try await task(false)
        return true
    } catch {
        let failure = CompanionFailure(error)
        if failure.isCancellation || handle?(failure) == true { return false }
        if !failure.busyRuns.isEmpty {
            prompt.wrappedValue = CompanionBusyPrompt(runs: failure.busyRuns) { try await task(true) }
        } else {
            toasts.show(.text(failure.message(t)), style: .error)
        }
        return false
    }
}

extension ToastCenter {
    func installed(_ plugin: CompanionPluginInstall, fallbackVersion: String? = nil) {
        success("companion.plugins.installedVersion", [
            "name": plugin.rpcName, "version": plugin.version ?? fallbackVersion ?? "",
        ])
    }
}

// MARK: - Plugin list

/// The providers installed on the Companion Server, with updates, installs
/// from GitHub or an archive, and a rescan of its plugins folder.
struct CompanionPluginsView: View {
    @State private var isAddingFromGitHub = false
    @State private var isPickingArchive = false
    @State private var replacing: CompanionSheet<(url: URL, id: String)>?
    @State private var busy: CompanionBusyPrompt?
    @State private var isWorking = false

    @Environment(CompanionStore.self) private var companion
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale

    var body: some View {
        WithPerceptionTracking {
            let list = companion.plugins.value
            ThemedForm {
                WithPerceptionTracking {
                    if let list {
                        Section {
                            if !list.installAllowed {
                                Label(t("companion.plugins.installOff"), systemImage: "lock")
                                    .themeForeground(.mutedForeground)
                            }
                            ForEach(list.errors, id: \.dir) { error in
                                Label(t("companion.plugins.loadError", ["dir": error.dir, "error": error.error]),
                                      systemImage: "exclamationmark.triangle")
                                    .font(.callout)
                                    .foregroundStyle(.orange)
                            }
                        } footer: {
                            Text([t("companion.plugins.description"), t("companion.plugins.warning")].joined(separator: "\n"))
                        }
                        updates(list)
                        Section(t("companion.plugins.title")) {
                            if list.plugins.isEmpty {
                                Text(t("companion.plugins.empty"))
                                    .themeForeground(.mutedForeground)
                            }
                            ForEach(list.plugins, id: \.id) { plugin in
                                AppFormLink(route: .companionPlugin(id: plugin.id)) {
                                    CompanionPluginRow(plugin: plugin)
                                }
                            }
                        }
                    }
                }
            }
            .disabled(isWorking)
            .loadStates(companion.plugins.phase(t), isEmpty: list == nil) {
                Task { await companion.loadPlugins() }
            } empty: {
                EmptyView()
            }
            .padListNavigationChrome(t("companion.plugins.title"), displayMode: .inline)
            .appPageAction {
                WithPerceptionTracking { addMenu(companion.plugins.value) }
            }
            .task { await companion.loadPlugins() }
            .appRefreshable { await companion.loadPlugins() }
            .sheet(isPresented: $isAddingFromGitHub) { CompanionGitHubInstallSheet() }
            .fileImporter(isPresented: $isPickingArchive, allowedContentTypes: [.gzip, .archive]) { result in
                switch result {
                case let .success(url): install(url, replace: false)
                case let .failure(error): toasts.show(companion: error, t)
                }
            }
            .alert(t("companion.plugins.replaceTitle"), isPresented: isReplacing, presenting: replacing) { pending in
                Button(t("companion.plugins.replace"), role: .destructive) { install(pending.value.url, replace: true) }
                Button(t("generic.cancel"), role: .cancel) {}
            } message: { pending in
                Text(t("companion.plugins.replaceDescription", ["id": pending.value.id]))
            }
            .companionBusyAlert($busy, toasts: toasts, t: t)
        }
    }

    private func addMenu(_ list: CompanionPluginList?) -> some View {
        Menu {
            Button(t("companion.plugins.fromGitHub"), systemImage: "arrow.down.circle") { isAddingFromGitHub = true }
                .disabled(list?.installAllowed != true)
            Button(t("companion.plugins.uploadArchive"), systemImage: "doc.zipper") { isPickingArchive = true }
                .disabled(list?.installAllowed != true)
            Divider()
            Button(t("companion.plugins.rescan"), systemImage: "arrow.clockwise", action: rescan)
        } label: {
            Label(t("companion.plugins.add"), systemImage: "plus")
        }
        .disabled(list == nil || isWorking)
    }

    private func updates(_ list: CompanionPluginList) -> some View {
        let count = list.plugins.filter(\.canUpdate).count
        let updatable = list.plugins.filter { $0.canUpdate && !$0.pinned }.count
        return Section {
            Button(t("companion.plugins.checkUpdates"), action: checkUpdates)
            if updatable > 0 {
                Button(t("companion.plugins.updateAll", count: updatable), action: updateAll)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if count > 0 {
                    Text(t("companion.plugins.updatesFound", count: count))
                }
                if let checked = list.updatesCheckedAt?.companionRelativeTime(locale) {
                    Text(t("companion.plugins.checkedAt", ["time": checked]))
                }
                if !list.githubToken {
                    Text(t("companion.plugins.noGitHubToken"))
                }
            }
        }
    }

    private var isReplacing: Binding<Bool> {
        Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } })
    }

    private func work(_ body: @escaping @MainActor () async -> Void) {
        isWorking = true
        Task {
            await body()
            isWorking = false
        }
    }

    private func install(_ url: URL, replace: Bool) {
        work {
            await companionGuard({ force in
                let plugin = try await companion.installArchive(at: url, replace: replace, force: force)
                toasts.installed(plugin)
            }, prompt: $busy, toasts: toasts, t: t) { failure in
                guard !replace, let id = failure.conflictingPluginId else { return false }
                replacing = .init((url, id))
                return true
            }
        }
    }

    private func rescan() {
        work {
            do {
                let result = try await companion.rescanPlugins()
                if result.changed.isEmpty {
                    toasts.show(.key("companion.plugins.rescanNothing"))
                } else {
                    toasts.show(.text(t("companion.plugins.rescanChanged", count: result.changed.count)), style: .success)
                }
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }

    private func checkUpdates() {
        work {
            do {
                let result = try await companion.checkPluginUpdates()
                if let error = result.errors.first {
                    toasts.show(.text(t("companion.plugins.updateCheckFailed", ["error": error.message])), style: .error)
                } else if result.updates.isEmpty {
                    toasts.success("companion.plugins.upToDate")
                } else {
                    toasts.show(.text(t("companion.plugins.updatesFound", count: result.updates.count)), style: .info)
                }
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }

    private func updateAll() {
        work {
            await companionGuard({ force in
                let result = try await companion.updateAllPlugins(force: force)
                let updated = result.results.filter(\.ok).count
                if updated > 0 {
                    toasts.show(.text(t("companion.plugins.updatedAll", count: updated)), style: .success)
                }
                if let failed = result.results.first(where: { !$0.ok }), let error = failed.error {
                    toasts.show(.text("\(failed.id): \(error.message)"), style: .error)
                }
            }, prompt: $busy, toasts: toasts, t: t)
        }
    }
}

/// A plugin in the list: its name, version, where it came from, its state
/// and whether an update waits.
private struct CompanionPluginRow: View {
    let plugin: CompanionPlugin

    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(plugin.rpcName)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    if let version = plugin.version {
                        Text(version)
                            .font(.caption)
                            .themeForeground(.mutedForeground)
                    }
                    if plugin.pinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .themeForeground(.mutedForeground)
                            .accessibilityLabel(t("companion.plugins.pinned"))
                    }
                }
                HStack(spacing: 6) {
                    CompanionPluginSourceBadge(plugin: plugin)
                    if !plugin.enabled {
                        Text(t("companion.status.disabled"))
                    } else if let status = plugin.status {
                        Text(t("companion.status.\(status.rawValue)"))
                            .foregroundStyle(status.tint)
                    }
                    if let update = plugin.update, plugin.canUpdate {
                        Text(t("companion.plugins.updateTo", ["version": update.latest]))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .font(.caption)
                .themeForeground(.mutedForeground)
                .lineLimit(1)
            }
        }
    }
}

struct CompanionPluginSourceBadge: View {
    let plugin: CompanionPlugin
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Text(t(plugin.overridesBundled ? "companion.plugins.source.override"
                : "companion.plugins.source.\(plugin.source.rawValue)"))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Color.secondary.opacity(0.14), in: Capsule())
        }
    }
}

// MARK: - Plugin

/// One plugin: on or off, its update, settings, actions, versions, pin,
/// restart and removal. It finds the plugin by its id in the server's list,
/// and closes when a reload of that list no longer has it.
struct CompanionPluginDetailView: View {
    let pluginId: String

    @State private var isUpdating = false
    @State private var isShowingVersions = false
    @State private var isConfirmingRemove = false
    @State private var isWorking = false
    @State private var asking: CompanionPluginActionStep?
    @State private var busy: CompanionBusyPrompt?

    @Environment(CompanionStore.self) private var companion
    @Environment(Router.self) private var router
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let plugin = companion.plugins.value?.plugins.first { $0.id == pluginId }
            ThemedForm {
                WithPerceptionTracking {
                    if let plugin {
                        overview(plugin)
                        if !plugin.settings.isEmpty {
                            CompanionPluginSettingsSection(plugin: plugin, busy: $busy)
                        }
                        if !plugin.actions.isEmpty {
                            Section {
                                ForEach(plugin.actions, id: \.id) { action in
                                    Button {
                                        run(action, plugin: plugin)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(action.label)
                                            if let description = action.rpcDescription {
                                                Text(description)
                                                    .font(.caption)
                                                    .themeForeground(.mutedForeground)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        manage(plugin)
                    }
                }
            }
            .disabled(isWorking)
            .loadStates(companion.plugins.phase(t), isEmpty: plugin == nil) {
                Task { await companion.loadPlugins() }
            } empty: {
                EmptyView()
            }
            .padListNavigationChrome(plugin?.rpcName ?? t("companion.plugins.title"), displayMode: .inline)
            .padPageTitle(plugin?.rpcName)
            // Opened again from Back and Forward after the list was dropped.
            .task { if companion.plugins.value == nil { await companion.loadPlugins() } }
            .appOnChange(of: companion.plugins.value?.plugins.map(\.id)) { _, ids in
                if let ids, !ids.contains(pluginId) { close() }
            }
            .sheet(isPresented: $isUpdating) {
                if let plugin { CompanionPluginUpdateSheet(plugin: plugin) }
            }
            .sheet(isPresented: $isShowingVersions) {
                if let plugin { CompanionPluginVersionsSheet(plugin: plugin) }
            }
            .sheet(item: $asking) { step in
                CompanionPluginActionSheet(pluginId: pluginId, initial: step)
            }
            .alert(
                t("companion.plugins.removeTitle", ["name": plugin?.rpcName ?? pluginId]),
                isPresented: $isConfirmingRemove
            ) {
                Button(t("companion.plugins.remove"), role: .destructive) { remove(plugin) }
                Button(t("generic.cancel"), role: .cancel) {}
            } message: {
                Text(t(plugin?.overridesBundled == true
                    ? "companion.plugins.removeOverrideDescription" : "companion.plugins.removeDescription"))
            }
            .companionBusyAlert($busy, toasts: toasts, t: t)
        }
    }

    private func overview(_ plugin: CompanionPlugin) -> some View {
        Section {
            Toggle(t("companion.plugins.enabled"), isOn: Binding(
                get: { plugin.enabled },
                set: { isOn in
                    guarded { force in try await companion.setPlugin(plugin.id, enabled: isOn, force: force) }
                }
            ))
            LabeledContent(t("companion.settings.status")) {
                HStack(spacing: 6) {
                    CompanionPluginSourceBadge(plugin: plugin)
                        .font(.caption)
                    if let status = plugin.status {
                        Text(t("companion.status.\(status.rawValue)"))
                            .foregroundStyle(status.tint)
                    }
                }
            }
            if let version = plugin.version {
                LabeledContent(t("companion.plugins.current"), value: version)
            }
            if plugin.busyRunCount > 0 {
                Text(t("companion.plugins.inUse", count: plugin.busyRunCount))
                    .foregroundStyle(.orange)
            }
            if let message = plugin.message {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
            if let error = plugin.updateError {
                Text(t("companion.plugins.updateCheckFailed", ["error": error]))
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            if let update = plugin.update, plugin.canUpdate {
                Button {
                    isUpdating = true
                } label: {
                    Label(t("companion.plugins.updateTo", ["version": update.latest]), systemImage: "arrow.up.circle")
                }
            }
        } footer: {
            if let description = plugin.rpcDescription { Text(description) }
        }
    }

    private func manage(_ plugin: CompanionPlugin) -> some View {
        Section {
            if plugin.canPin || plugin.canRollback {
                Button(t("companion.plugins.versions.open")) { isShowingVersions = true }
            }
            if plugin.canPin {
                Button(t(plugin.pinned ? "companion.plugins.unpin" : "companion.plugins.pin")) {
                    let pinned = !plugin.pinned
                    perform {
                        try await companion.setPlugin(plugin.id, pinned: pinned)
                        toasts.success(pinned ? "companion.plugins.pinnedToast" : "companion.plugins.unpinned")
                    }
                }
            }
            if let homepage = plugin.homepage.flatMap(URL.init(string:)) {
                Link(destination: homepage) {
                    Label(t("companion.plugins.homepage"), systemImage: "safari")
                }
            }
            if plugin.enabled {
                Button(t("companion.plugins.restart")) {
                    guarded { force in
                        try await companion.restartPlugin(plugin.id, force: force)
                        toasts.success("companion.plugins.restarted")
                    }
                }
            }
            if plugin.removable {
                Button(t("companion.plugins.remove"), role: .destructive) { isConfirmingRemove = true }
            }
        }
    }

    private func perform(_ task: @escaping @MainActor () async throws -> Void) {
        isWorking = true
        Task {
            defer { isWorking = false }
            do { try await task() } catch { toasts.show(companion: error, t) }
        }
    }

    /// A change that stops the plugin: on `PLUGIN_BUSY` it asks before
    /// stopping the runs' downloads with `force`.
    private func guarded(_ task: @escaping @MainActor (Bool) async throws -> Void) {
        isWorking = true
        Task {
            await companionGuard(task, prompt: $busy, toasts: toasts, t: t)
            isWorking = false
        }
    }

    private func run(_ action: CompanionPluginAction, plugin: CompanionPlugin) {
        // An action with fields asks for them first.
        if !action.inputs.isEmpty {
            asking = .first(action)
            return
        }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                let result = try await companion.runPluginAction(plugin.id, actionId: action.id)
                if let next = CompanionPluginActionStep.next(action, result) {
                    asking = next
                } else {
                    toasts.show(
                        .text(result.message.isEmpty ? t("companion.plugins.actionDone") : result.message),
                        style: result.ok ? .success : .error
                    )
                }
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }

    private func remove(_ plugin: CompanionPlugin?) {
        guard let plugin else { return }
        guarded { force in
            try await companion.removePlugin(plugin.id, force: force)
            toasts.success("companion.plugins.removed", ["name": plugin.rpcName])
            // Removing an override brings the bundled plugin back under its id.
            if !plugin.overridesBundled { close() }
        }
    }

    /// Leaves the page wherever it is open, and Forward no longer reaches it.
    private func close() {
        router.dismissRoutes { $0 == .companionPlugin(id: pluginId) }
    }
}

// MARK: - Plugin settings

/// The settings a plugin declares. Secrets and files are write-only: the
/// server only says whether one is stored.
private struct CompanionPluginSettingsSection: View {
    let plugin: CompanionPlugin
    /// Owned by the plugin page, which shows the prompt.
    @Binding var busy: CompanionBusyPrompt?

    private enum FileChange: Equatable {
        case upload(name: String, content: String)
        case clear
    }

    @State private var draft: [String: Any?] = [:]
    @State private var files: [String: FileChange] = [:]
    @State private var clearedSecrets: Set<String> = []
    @State private var picking: String?
    @State private var isSaving = false

    @Environment(CompanionStore.self) private var companion
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale

    var body: some View {
        WithPerceptionTracking {
            Section {
                ForEach(plugin.settings, id: \.key) { spec in
                    WithPerceptionTracking { row(spec) }
                }
                Button(t("companion.plugins.saveSettings"), action: save)
                    .disabled(changes.isEmpty || isSaving)
                if !changes.isEmpty {
                    Button(t("companion.admin.discard"), action: reset)
                }
            } header: {
                Text(t("companion.plugins.settings"))
            }
            .onAppear(perform: reset)
            .appOnChange(of: plugin) { reset() }
            .fileImporter(
                isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }),
                allowedContentTypes: [.item]
            ) { result in
                guard let key = picking, let spec = plugin.settings.first(where: { $0.key == key }) else { return }
                picking = nil
                switch result {
                case let .success(url): read(url, for: spec)
                case let .failure(error): toasts.show(companion: error, t)
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ spec: CompanionPluginSetting) -> some View {
        let stored = plugin.values.first { $0.key == spec.key }
        VStack(alignment: .leading, spacing: 6) {
            switch spec.type {
            case .boolean:
                Toggle(spec.label, isOn: Binding(
                    get: { draft[spec.key] as? Bool ?? false },
                    set: { draft.updateValue($0, forKey: spec.key) }
                ))
            case .select:
                Picker(spec.label, selection: Binding(
                    get: { draft[spec.key] as? String ?? "" },
                    set: { draft.updateValue($0.isEmpty ? nil : $0, forKey: spec.key) }
                )) {
                    Text(verbatim: "—").tag("")
                    ForEach(spec.options, id: \.self) { Text($0).tag($0) }
                }
            case .number:
                LabeledContent(spec.label) {
                    TextField(spec.label, text: Binding(
                        get: { (draft[spec.key] as? Double).map { $0.rounded() == $0 ? String(Int64($0)) : String($0) } ?? "" },
                        set: { draft.updateValue(Double($0.trimmingCharacters(in: .whitespaces)), forKey: spec.key) }
                    ), prompt: Text(spec.placeholder ?? ""))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .appNumberField()
                }
            case .string:
                LabeledContent(spec.label) {
                    TextField(spec.label, text: textBinding(spec.key), prompt: Text(spec.placeholder ?? ""))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .appAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            case .text:
                Text(spec.label)
                TextEditor(text: textBinding(spec.key))
                    .font(.callout.monospaced())
                    .frame(minHeight: 100)
            case .secret:
                LabeledContent(spec.label) {
                    HStack(spacing: 6) {
                        SecureField(spec.label, text: textBinding(spec.key), prompt: Text(
                            clearedSecrets.contains(spec.key) ? t("companion.plugins.willClear")
                                : stored?.isSet == true ? t("companion.admin.secretSet")
                                : spec.placeholder ?? t("companion.admin.secretUnset")
                        ))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        if stored?.isSet == true, !clearedSecrets.contains(spec.key) {
                            Button(t("companion.plugins.clear")) {
                                clearedSecrets.insert(spec.key)
                                draft.updateValue("", forKey: spec.key)
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                    }
                }
            case .file:
                LabeledContent(spec.label) {
                    HStack(spacing: 8) {
                        Button(t(stored?.isSet == true || files[spec.key] != nil
                            ? "companion.plugins.replaceFile" : "companion.plugins.chooseFile")) {
                            picking = spec.key
                        }
                        .buttonStyle(.borderless)
                        if files[spec.key] != nil {
                            Button(t("companion.admin.discard")) { files[spec.key] = nil }
                                .buttonStyle(.borderless)
                        } else if stored?.isSet == true {
                            Button(t("companion.plugins.clear"), role: .destructive) { files[spec.key] = .clear }
                                .buttonStyle(.borderless)
                        }
                    }
                }
                Text(fileStatus(spec, stored: stored))
                    .font(.caption)
                    .themeForeground(.mutedForeground)
            }
            if let description = spec.rpcDescription {
                Text(description)
                    .font(.caption)
                    .themeForeground(.mutedForeground)
            }
        }
    }

    private func textBinding(_ key: String) -> Binding<String> {
        Binding(get: { draft[key] as? String ?? "" }, set: { draft.updateValue($0, forKey: key) })
    }

    private func fileStatus(_ spec: CompanionPluginSetting, stored: CompanionPluginValue?) -> String {
        switch files[spec.key] {
        case .clear: return t("companion.plugins.willClear")
        case let .upload(name, _): return t("companion.plugins.fileReady", ["name": name])
        case nil:
            guard let stored, stored.isSet else { return t("companion.plugins.fileNone") }
            let size = String(max(1, Int((Double(stored.sizeBytes ?? 0) / 1024).rounded())))
            let time = stored.updatedAt?.companionRelativeTime(locale) ?? ""
            return t("companion.plugins.fileStored", ["size": size, "time": time])
        }
    }

    private func read(_ url: URL, for spec: CompanionPluginSetting) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard Int64(size) <= spec.maxBytes else {
                toasts.show(.text(t("companion.plugins.fileTooLarge", ["size": String(spec.maxBytes / 1024)])), style: .error)
                return
            }
            let data = try Data(contentsOf: url)
            files[spec.key] = .upload(name: url.lastPathComponent, content: String(decoding: data, as: UTF8.self))
        } catch {
            toasts.show(companion: error, t)
        }
    }

    /// What the server stores for each setting, as the draft starts.
    private func stored(_ spec: CompanionPluginSetting) -> Any? {
        let json = plugin.values.first { $0.key == spec.key }?.valueJson
        switch spec.type {
        case .boolean: return CompanionJSON.bool(json)
        case .number: return CompanionJSON.number(json)
        case .secret, .file: return nil
        default: return CompanionJSON.string(json)
        }
    }

    private var changes: [String: Any?] {
        var out: [String: Any?] = [:]
        for spec in plugin.settings {
            switch spec.type {
            case .file:
                switch files[spec.key] {
                case .clear: out.updateValue(nil, forKey: spec.key)
                case let .upload(_, content): out.updateValue(["content": content], forKey: spec.key)
                case nil: break
                }
            case .secret:
                let text = draft[spec.key] as? String ?? ""
                if !text.isEmpty {
                    out.updateValue(text, forKey: spec.key)
                } else if clearedSecrets.contains(spec.key) {
                    out.updateValue(nil, forKey: spec.key)
                }
            default:
                let value = draft[spec.key] ?? nil
                let normalized: Any? = (value as? String)?.isEmpty == true ? nil : value
                if !Self.same(normalized, stored(spec)) { out.updateValue(normalized, forKey: spec.key) }
            }
        }
        return out
    }

    private static func same(_ lhs: Any?, _ rhs: Any?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (left as Bool, right as Bool): left == right
        case let (left as Double, right as Double): left == right
        case let (left as String, right as String): left == right
        default: false
        }
    }

    private func reset() {
        var values: [String: Any?] = [:]
        for spec in plugin.settings { values.updateValue(stored(spec), forKey: spec.key) }
        draft = values
        files = [:]
        clearedSecrets = []
    }

    private func save() {
        let values = changes
        guard !values.isEmpty else { return }
        isSaving = true
        Task {
            // Saving restarts the plugin, which would stop runs' downloads.
            await companionGuard({ force in
                try await companion.savePluginSettings(plugin.id, values: values, force: force)
                toasts.success("companion.plugins.settingsSaved")
            }, prompt: $busy, toasts: toasts, t: t)
            isSaving = false
        }
    }
}

// MARK: - Updates and versions

/// Release notes as text, with their links and emphasis.
struct CompanionReleaseNotes: View {
    let notes: String?
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            if let notes, !notes.isEmpty {
                Text((try? AttributedString(
                    markdown: notes, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
                )) ?? AttributedString(notes))
                .font(.callout)
                .textSelection(.enabled)
            } else {
                Text(t("companion.plugins.noNotes"))
                    .themeForeground(.mutedForeground)
            }
        }
    }
}

/// Asks before updating a plugin to its newest release, with the notes.
private struct CompanionPluginUpdateSheet: View {
    let plugin: CompanionPlugin

    @State private var busy: CompanionBusyPrompt?
    @State private var isWorking = false

    @Environment(CompanionStore.self) private var companion
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WithPerceptionTracking {
            AppEditorStack {
                WithPerceptionTracking {
                    ThemedForm {
                        WithPerceptionTracking {
                            if let update = plugin.update {
                                Section {
                                    Text(t("companion.plugins.updateFrom", [
                                        "current": plugin.version ?? "?",
                                        "date": update.publishedAt?.companionDate(locale) ?? "",
                                    ]))
                                    if let kind = update.kind {
                                        LabeledContent(update.latest, value: t("companion.plugins.kind.\(kind.rawValue)"))
                                    }
                                    if update.kind == .major {
                                        Label(t("companion.plugins.majorWarning"), systemImage: "exclamationmark.triangle")
                                            .foregroundStyle(.orange)
                                    }
                                    if plugin.pinned {
                                        Label(t("companion.plugins.pinnedUpdate"), systemImage: "pin")
                                    }
                                }
                                Section {
                                    CompanionReleaseNotes(notes: update.notes)
                                    if let link = URL(string: update.url) {
                                        Link(t("companion.plugins.onGitHub"), destination: link)
                                    }
                                }
                            }
                        }
                    }
                    .disabled(isWorking)
                    .navigationTitle(t("companion.plugins.updateTitle", [
                        "name": plugin.rpcName, "version": plugin.update?.latest ?? "",
                    ]))
                    .appTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            WithPerceptionTracking { AppCancelButton { dismiss() } }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            WithPerceptionTracking {
                                if isWorking {
                                    ProgressView()
                                } else {
                                    AppSaveButton(
                                        title: t("companion.plugins.updateTo", ["version": plugin.update?.latest ?? ""]),
                                        action: update
                                    )
                                }
                            }
                        }
                    }
                }
            }
            .interactiveDismissDisabled(isWorking)
            .companionBusyAlert($busy, toasts: toasts, t: t)
        }
    }

    private func update() {
        guard let tag = plugin.update?.tag else { return }
        isWorking = true
        Task {
            await companionGuard({ force in
                let installed = try await companion.updatePlugin(plugin.id, version: tag, force: force)
                toasts.installed(installed, fallbackVersion: plugin.update?.latest)
                dismiss()
            }, prompt: $busy, toasts: toasts, t: t)
            isWorking = false
        }
    }
}

/// The releases of a plugin's repository and the versions the server kept,
/// to install any of them or roll back.
private struct CompanionPluginVersionsSheet: View {
    let plugin: CompanionPlugin

    @State private var versions: CompanionPluginVersions?
    @State private var failure: CompanionFailure?
    @State private var expanded: String?
    @State private var working: String?
    @State private var busy: CompanionBusyPrompt?

    @Environment(CompanionStore.self) private var companion
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WithPerceptionTracking {
            AppSheetStack {
                WithPerceptionTracking {
                    ThemedForm {
                        WithPerceptionTracking {
                            Section {
                                Text(plugin.repository.map {
                                    t("companion.plugins.versions.description", [
                                        "repository": $0, "version": plugin.version ?? "?",
                                    ])
                                } ?? t("companion.plugins.versions.notLinked"))
                                .themeForeground(.mutedForeground)
                            }
                            if let versions {
                                if !versions.releases.isEmpty {
                                    Section(t("companion.plugins.versions.releases")) {
                                        ForEach(versions.releases, id: \.tag) { release in
                                            WithPerceptionTracking { releaseRow(release, installAllowed: versions.installAllowed) }
                                        }
                                    }
                                }
                                Section {
                                    if versions.previous.isEmpty {
                                        Text(t("companion.plugins.versions.noSaved"))
                                            .themeForeground(.mutedForeground)
                                    }
                                    ForEach(versions.previous, id: \.version) { saved in
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(saved.version)
                                                Text(t("companion.plugins.versions.savedAt", [
                                                    "date": saved.savedAt.companionDate(locale) ?? "",
                                                ]))
                                                .font(.caption)
                                                .themeForeground(.mutedForeground)
                                            }
                                            Spacer()
                                            if working == "saved:\(saved.version)" {
                                                ProgressView()
                                            } else {
                                                Button(t("companion.plugins.versions.rollback")) {
                                                    change("saved:\(saved.version)") { force in
                                                        try await companion.rollbackPlugin(
                                                            plugin.id, version: saved.version, force: force
                                                        )
                                                    }
                                                }
                                                .buttonStyle(.borderless)
                                            }
                                        }
                                    }
                                } header: {
                                    Text(t("companion.plugins.versions.saved"))
                                } footer: {
                                    if !versions.previous.isEmpty {
                                        Text(t("companion.plugins.versions.rollbackPins"))
                                    }
                                }
                            }
                        }
                    }
                    .disabled(working != nil)
                    .overlay {
                        if versions == nil {
                            if let failure {
                                ErrorStateView(message: failure.message(t)) { Task { await load() } }
                            } else {
                                LoadingStateView()
                            }
                        }
                    }
                    .appSheetBar(
                        t("companion.plugins.versions.title", ["name": plugin.rpcName]), close: .cancellation
                    ) { dismiss() }
                }
            }
            .appResizableSheet()
            .task { await load() }
            .companionBusyAlert($busy, toasts: toasts, t: t)
        }
    }

    @ViewBuilder
    private func releaseRow(_ release: CompanionPluginRelease, installAllowed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    expanded = expanded == release.tag ? nil : release.tag
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded == release.tag ? "chevron.down" : "chevron.right")
                            .font(.caption)
                        Text(release.version)
                        if release.prerelease {
                            Text(t("companion.plugins.prerelease"))
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                        if let date = release.publishedAt?.companionDate(locale) {
                            Text(date)
                                .font(.caption)
                                .themeForeground(.mutedForeground)
                        }
                    }
                }
                .buttonStyle(.plain)
                Spacer()
                if release.installed {
                    Text(t("companion.plugins.current"))
                        .font(.caption)
                        .themeForeground(.mutedForeground)
                } else if working == release.tag {
                    ProgressView()
                } else if installAllowed {
                    Button(t("companion.plugins.versions.install")) {
                        change(release.tag) { force in
                            try await companion.updatePlugin(plugin.id, version: release.tag, force: force)
                        }
                    }
                    .buttonStyle(.borderless)
                }
            }
            if expanded == release.tag {
                CompanionReleaseNotes(notes: release.notes)
                if let link = URL(string: release.url) {
                    Link(t("companion.plugins.onGitHub"), destination: link)
                        .font(.callout)
                }
            }
        }
    }

    private func load() async {
        failure = nil
        do {
            versions = try await companion.pluginVersions(plugin.id)
        } catch {
            failure = CompanionFailure(error)
        }
    }

    private func change(_ key: String, _ task: @escaping @MainActor (Bool) async throws -> CompanionPluginInstall) {
        working = key
        Task {
            await companionGuard({ force in
                toasts.installed(try await task(force))
                dismiss()
            }, prompt: $busy, toasts: toasts, t: t)
            working = nil
        }
    }
}

// MARK: - GitHub

/// Installs a plugin from the releases of a GitHub repository.
private struct CompanionGitHubInstallSheet: View {
    @State private var draft = ""
    @State private var subdir = ""
    @State private var showsPrereleases = false
    @State private var releases: CompanionGitHubReleases?
    @State private var selected: String?
    @State private var isLooking = false
    @State private var isInstalling = false
    @State private var replacing: String?
    @State private var busy: CompanionBusyPrompt?

    @Environment(CompanionStore.self) private var companion
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WithPerceptionTracking {
            AppEditorStack {
                WithPerceptionTracking {
                    ThemedForm {
                        WithPerceptionTracking {
                            Section {
                                TextField(t("companion.plugins.github.repo"), text: $draft, prompt: Text(verbatim: "owner/name"))
                                    .appAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .submitLabel(.search)
                                    .onSubmit(lookUp)
                                Button {
                                    lookUp()
                                } label: {
                                    HStack {
                                        Text(t("companion.plugins.github.lookUp"))
                                        if isLooking {
                                            Spacer()
                                            ProgressView()
                                        }
                                    }
                                }
                                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || isLooking)
                            } footer: {
                                Text([t("companion.plugins.github.description"), t("companion.plugins.warning")]
                                    .joined(separator: "\n"))
                            }
                            if let releases {
                                Section {
                                    if let id = releases.pluginId {
                                        Text(t("companion.plugins.github.linked", ["id": id]))
                                            .font(.callout)
                                            .themeForeground(.mutedForeground)
                                    }
                                    Toggle(t("companion.plugins.github.prerelease"), isOn: $showsPrereleases)
                                    if shown.isEmpty {
                                        Text(t("companion.plugins.github.noReleases"))
                                            .themeForeground(.mutedForeground)
                                    } else {
                                        Picker(t("companion.plugins.github.releases"), selection: $selected) {
                                            ForEach(shown, id: \.tag) { release in
                                                Text(releaseTitle(release)).tag(Optional(release.tag))
                                            }
                                        }
                                    }
                                    TextField(t("companion.plugins.github.subdir"), text: $subdir)
                                        .appAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                }
                                if let release {
                                    Section {
                                        CompanionReleaseNotes(notes: release.notes)
                                        if let link = URL(string: release.url) {
                                            Link(t("companion.plugins.onGitHub"), destination: link)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .disabled(isInstalling)
                    .navigationTitle(t("companion.plugins.github.title"))
                    .appTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            WithPerceptionTracking { AppCancelButton { dismiss() } }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            WithPerceptionTracking {
                                if isInstalling {
                                    ProgressView()
                                } else {
                                    AppSaveButton(
                                        title: t("companion.plugins.github.installVersion", [
                                            "version": release?.version ?? "",
                                        ])
                                    ) { install(replace: false) }
                                    .disabled(release == nil || releases?.installAllowed == false)
                                }
                            }
                        }
                    }
                }
            }
            .interactiveDismissDisabled(isInstalling)
            .appOnChange(of: shown.map(\.tag)) { choose() }
            .alert(t("companion.plugins.replaceTitle"), isPresented: Binding(
                get: { replacing != nil }, set: { if !$0 { replacing = nil } }
            ), presenting: replacing) { _ in
                Button(t("companion.plugins.replace"), role: .destructive) { install(replace: true) }
                Button(t("generic.cancel"), role: .cancel) {}
            } message: { id in
                Text(t("companion.plugins.replaceGitHubDescription", ["id": id]))
            }
            .companionBusyAlert($busy, toasts: toasts, t: t)
        }
    }

    private var shown: [CompanionPluginRelease] {
        (releases?.releases ?? []).filter { showsPrereleases || !$0.prerelease }
    }

    private var release: CompanionPluginRelease? {
        shown.first { $0.tag == selected }
    }

    private func releaseTitle(_ release: CompanionPluginRelease) -> String {
        var parts = [release.version]
        if release.prerelease { parts.append(t("companion.plugins.prerelease")) }
        if release.installed { parts.append(t("companion.plugins.current")) }
        if let date = release.publishedAt?.companionDate(locale) { parts.append(date) }
        return parts.joined(separator: " · ")
    }

    /// A release URL names its tag; otherwise the newest one shown.
    private func choose() {
        guard !shown.contains(where: { $0.tag == selected }) else { return }
        let named = releases?.tag.flatMap { tag in shown.first { $0.tag == tag } }
        selected = (named ?? shown.first)?.tag
    }

    private func lookUp() {
        let repository = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !repository.isEmpty, !isLooking else { return }
        isLooking = true
        Task {
            defer { isLooking = false }
            do {
                let found = try await companion.githubReleases(repository: repository)
                releases = found
                selected = nil
                if found.releases.allSatisfy(\.prerelease), !found.releases.isEmpty { showsPrereleases = true }
                choose()
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }

    private func install(replace: Bool) {
        guard let releases, let release else { return }
        let folder = subdir.trimmingCharacters(in: .whitespacesAndNewlines)
        isInstalling = true
        Task {
            await companionGuard({ force in
                let plugin = try await companion.installFromGitHub(
                    repository: releases.repository, version: release.tag, prerelease: release.prerelease,
                    subdir: folder.isEmpty ? nil : folder, replace: replace, force: force
                )
                toasts.installed(plugin, fallbackVersion: release.version)
                for warning in plugin.warnings { toasts.show(.text(warning), style: .info) }
                dismiss()
            }, prompt: $busy, toasts: toasts, t: t) { failure in
                guard !replace, let id = failure.conflictingPluginId else { return false }
                replacing = id
                return true
            }
            isInstalling = false
        }
    }
}

/// What the action sheet asks for: the action's own fields, or the
/// follow-up a result asked for (a two-step code).
struct CompanionPluginActionStep: Identifiable {
    let id = UUID()
    let action: CompanionPluginAction
    /// The follow-up being answered; nil for the action's own fields.
    let step: String?
    let inputs: [CompanionPluginInput]
    let message: String?

    static func first(_ action: CompanionPluginAction) -> Self {
        .init(action: action, step: nil, inputs: action.inputs, message: nil)
    }

    static func next(_ action: CompanionPluginAction, _ result: CompanionActionResult) -> Self? {
        guard let next = result.next else { return nil }
        let message = [result.message, next.message].filter { !$0.isEmpty }.joined(separator: "\n")
        return .init(action: action, step: next.step, inputs: next.inputs, message: message.isEmpty ? nil : message)
    }
}

/// Asks for an action's fields, runs it, and keeps asking while the plugin
/// answers with a follow-up. The values live only in this sheet: they go to
/// the server once and are dropped when it closes. A failed answer keeps it
/// open with the plugin's message, so a mistyped password can be fixed.
struct CompanionPluginActionSheet: View {
    let pluginId: String

    @State private var current: CompanionPluginActionStep
    @State private var text: [String: String] = [:]
    @State private var flags: [String: Bool] = [:]
    @State private var failure: String?
    @State private var isRunning = false

    @Environment(CompanionStore.self) private var companion
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.dismiss) private var dismiss

    init(pluginId: String, initial: CompanionPluginActionStep) {
        self.pluginId = pluginId
        _current = State(initialValue: initial)
    }

    var body: some View {
        WithPerceptionTracking {
            AppEditorStack {
                WithPerceptionTracking {
                    form
                        .navigationTitle(current.action.label)
                        .appTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                WithPerceptionTracking { AppCancelButton { dismiss() } }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                WithPerceptionTracking {
                                    if isRunning {
                                        ProgressView()
                                    } else {
                                        AppSaveButton(
                                            title: current.step == nil
                                                ? current.action.label : t("companion.plugins.actionContinue"),
                                            action: submit
                                        )
                                        .disabled(isMissing)
                                    }
                                }
                            }
                        }
                }
            }
            .interactiveDismissDisabled(isRunning)
            .onAppear(perform: fill)
            .appOnChange(of: current.id) { fill() }
        }
    }

    private var form: some View {
        ThemedForm {
            WithPerceptionTracking {
                Section {
                    ForEach(current.inputs, id: \.key) { input in
                        WithPerceptionTracking { field(input) }
                    }
                } header: {
                    if let message = current.message ?? current.action.rpcDescription {
                        Text(message).textCase(nil)
                    }
                } footer: {
                    if let failure {
                        Text(failure).foregroundStyle(.red)
                    }
                }
            }
        }
        .disabled(isRunning)
    }

    @ViewBuilder
    private func field(_ input: CompanionPluginInput) -> some View {
        let label = input.required ? "\(input.label) *" : input.label
        VStack(alignment: .leading, spacing: 4) {
            switch input.type {
            case .boolean:
                Toggle(label, isOn: Binding(get: { flags[input.key] ?? false }, set: { flags[input.key] = $0 }))
            case .select:
                Picker(label, selection: binding(input.key)) {
                    if !input.required { Text(verbatim: "—").tag("") }
                    ForEach(input.options, id: \.self) { Text($0).tag($0) }
                }
            case .text:
                Text(label)
                TextEditor(text: binding(input.key))
                    .font(.callout.monospaced())
                    .frame(minHeight: 100)
            case .secret:
                LabeledContent(label) {
                    SecureField(label, text: binding(input.key), prompt: Text(input.placeholder ?? ""))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .onSubmit(submit)
                }
            case .number:
                LabeledContent(label) {
                    TextField(label, text: binding(input.key), prompt: Text(input.placeholder ?? ""))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .appNumberField()
                        .onSubmit(submit)
                }
            case .string:
                LabeledContent(label) {
                    TextField(label, text: binding(input.key), prompt: Text(input.placeholder ?? ""))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .appAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(submit)
                }
            }
            if let description = input.rpcDescription {
                Text(description)
                    .font(.caption)
                    .themeForeground(.mutedForeground)
            }
        }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { text[key] ?? "" }, set: { text[key] = $0 })
    }

    private var isMissing: Bool {
        current.inputs.contains { input in
            input.required && input.type != .boolean
                && (text[input.key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Each field's default; secrets never have one.
    private func fill() {
        text = [:]
        flags = [:]
        failure = nil
        for input in current.inputs {
            if input.type == .boolean {
                flags[input.key] = CompanionJSON.bool(input.defaultJson) ?? false
            } else if let value = CompanionJSON.string(input.defaultJson) {
                text[input.key] = value
            }
        }
    }

    /// Only the fields with a value: the server gives the rest their default.
    private var values: [String: Any?] {
        var values: [String: Any?] = [:]
        for input in current.inputs {
            if input.type == .boolean {
                values[input.key] = flags[input.key] ?? false
                continue
            }
            let raw = text[input.key] ?? ""
            // Keep a password exactly as typed.
            let value = input.type == .secret ? raw : raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            values[input.key] = input.type == .number ? Double(value).map { $0 as Any } ?? value : value
        }
        return values
    }

    private func submit() {
        guard !isRunning, !isMissing else { return }
        let step = current
        let inputs = values
        isRunning = true
        failure = nil
        Task {
            defer { isRunning = false }
            do {
                let result = try await companion.runPluginAction(
                    pluginId, actionId: step.action.id, inputs: inputs, step: step.step
                )
                if let next = CompanionPluginActionStep.next(step.action, result) {
                    current = next
                } else if result.ok {
                    toasts.show(
                        .text(result.message.isEmpty ? t("companion.plugins.actionDone") : result.message),
                        style: .success
                    )
                    dismiss()
                } else {
                    failure = result.message.isEmpty ? t("companion.plugins.actionFailed") : result.message
                }
            } catch {
                failure = CompanionFailure(error).message(t)
            }
        }
    }
}
