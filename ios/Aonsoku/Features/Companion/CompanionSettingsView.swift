import AonsokuCoreGenerated
import AonsokuKit
import Perception
import SwiftUI

/// The Companion Server this device uses: its address and token, what it
/// offers, and, for its admin, its settings and plugins. The connection
/// belongs to the device, not to an account.
struct CompanionSettingsView: View {
    @State private var url = ""
    @State private var token = ""
    @State private var didPrefill = false
    @State private var isConnecting = false
    @State private var isConfirmingDisconnect = false

    @Environment(CompanionStore.self) private var companion
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            ThemedForm {
                WithPerceptionTracking {
                    connection
                    if companion.isConfigured {
                        status
                    }
                    if let capabilities = companion.capabilities, companion.isConnected {
                        modules(capabilities)
                        CompanionServicesSection()
                        Section {
                            NavigationLink {
                                CompanionServerSettingsView()
                            } label: {
                                Label {
                                    Text(t("companion.admin.title"))
                                } icon: {
                                    SettingsIcon(systemImage: "slider.horizontal.3")
                                }
                            }
                            NavigationLink {
                                CompanionPluginsView()
                            } label: {
                                Label {
                                    HStack {
                                        Text(t("companion.plugins.title"))
                                        Spacer()
                                        if companion.pluginUpdateCount > 0 {
                                            Text(String(companion.pluginUpdateCount))
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(Color.accentColor, in: Capsule())
                                        }
                                    }
                                } icon: {
                                    SettingsIcon(systemImage: "puzzlepiece.extension")
                                }
                            }
                        } footer: {
                            Text(t("companion.admin.description"))
                        }
                    }
                }
            }
            .navigationTitle(t("companion.settings.title"))
            .disabled(isConnecting)
            .onAppear(perform: prefill)
            .appOnChange(of: companion.connection?.url) { prefill(force: true) }
            .task {
                if case .failed = companion.status { await companion.refresh() }
            }
            .confirmationDialog(
                t("companion.settings.disconnect"), isPresented: $isConfirmingDisconnect, titleVisibility: .visible
            ) {
                Button(t("companion.settings.disconnect"), role: .destructive, action: disconnect)
                Button(t("generic.cancel"), role: .cancel) {}
            }
        }
    }

    private var connection: some View {
        Section {
            URLField(title: t("companion.settings.url"), text: $url, prompt: "http://192.168.1.10:4545")
                .onSubmit(connect)
            SecureField(
                t("companion.settings.token"), text: $token,
                prompt: Text(companion.connection?.hasToken == true
                    ? t("companion.admin.secretSet") : t("companion.settings.token"))
            )
            .textContentType(.password)
            .onSubmit(connect)
            Button {
                connect()
            } label: {
                HStack {
                    Text(t("companion.settings.save"))
                    if isConnecting {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty)
        } header: {
            Text(t("companion.settings.title"))
        } footer: {
            Text([
                t("companion.settings.description"), t("companion.settings.urlInfo"), t("companion.settings.tokenInfo"),
            ].joined(separator: "\n"))
        }
    }

    private var status: some View {
        Section {
            LabeledContent(t("companion.settings.status")) {
                switch companion.status {
                case .connected:
                    Label(
                        t("companion.settings.connected", ["version": companion.capabilities?.serverVersion ?? ""]),
                        systemImage: "checkmark.circle.fill"
                    )
                    .foregroundStyle(.green)
                case .checking:
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(t("companion.settings.checking"))
                    }
                case .failed, .notConfigured:
                    Label(t("companion.settings.failed"), systemImage: "xmark.circle.fill")
                        .foregroundStyle(.red)
                }
            }
            if case let .failed(failure) = companion.status {
                Text(failure.message(t))
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            Button(t("companion.settings.test")) {
                Task { await companion.refresh() }
            }
            .disabled(companion.status == .checking)
            Button(t("companion.settings.disconnect"), role: .destructive) {
                isConfirmingDisconnect = true
            }
        }
    }

    private func modules(_ capabilities: CompanionCapabilities) -> some View {
        Group {
            Section(t("companion.settings.modules")) {
                moduleRow("companion.module.discovery", on: capabilities.modules.discovery.enabled)
                moduleRow("companion.module.workflow", on: capabilities.modules.workflow.enabled)
                LabeledContent(t("companion.module.library")) {
                    Text(t(!capabilities.modules.library.enabled ? "companion.status.disabled"
                        : capabilities.modules.library.readOnly ? "companion.status.readOnly" : "companion.status.enabled"))
                }
                moduleRow("companion.module.coordination", on: capabilities.modules.coordination.enabled)
            }
            if !capabilities.providers.isEmpty {
                Section(t("companion.settings.providers")) {
                    ForEach(capabilities.providers, id: \.id) { provider in
                        LabeledContent {
                            Text(t("companion.status.\(provider.status.rawValue)"))
                                .foregroundStyle(provider.status.tint)
                        } label: {
                            Text(provider.rpcName)
                            if let message = provider.message, provider.status != .healthy {
                                Text(message)
                            }
                        }
                    }
                }
            }
        }
    }

    private func moduleRow(_ key: String, on: Bool) -> some View {
        LabeledContent(t(key)) {
            Text(t(on ? "companion.status.enabled" : "companion.status.disabled"))
        }
    }

    private func prefill() { prefill(force: false) }

    private func prefill(force: Bool) {
        guard force || !didPrefill else { return }
        didPrefill = true
        url = companion.connection?.url ?? ""
        token = ""
    }

    private func connect() {
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty, !isConnecting else { return }
        let secret = token.trimmingCharacters(in: .whitespacesAndNewlines)
        isConnecting = true
        Task {
            defer { isConnecting = false }
            do {
                try await companion.connect(url: address, token: secret.isEmpty ? nil : secret)
                token = ""
                toasts.success("companion.settings.saved")
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }

    private func disconnect() {
        Task {
            do {
                try await companion.disconnect()
                url = ""
                token = ""
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }
}

extension CompanionProviderStatus {
    var tint: Color {
        switch self {
        case .healthy: .green
        case .degraded: .orange
        case .unavailable: .red
        }
    }
}

/// The helper processes the server runs, and a way to start one early.
private struct CompanionServicesSection: View {
    @State private var warming: Set<String> = []

    @Environment(CompanionStore.self) private var companion
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            Group {
                if let services = companion.services.value, !services.isEmpty {
                    Section(t("companion.settings.services")) {
                        ForEach(services, id: \.id) { service in
                            LabeledContent {
                                HStack(spacing: 8) {
                                    Text(t("companion.status.\(service.status.rawValue)"))
                                        .foregroundStyle(service.status.tint)
                                    if service.type == .process, service.status == .stopped || service.status == .failed {
                                        Button(t("companion.settings.warmup")) { warmUp(service.id) }
                                            .disabled(warming.contains(service.id))
                                    }
                                }
                            } label: {
                                Text(service.rpcName)
                                if let message = service.message {
                                    Text(message)
                                }
                            }
                        }
                    }
                }
            }
            .task { await companion.loadServices() }
        }
    }

    private func warmUp(_ id: String) {
        warming.insert(id)
        Task {
            defer { warming.remove(id) }
            do {
                try await companion.warmUp(serviceId: id)
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }
}

extension CompanionServiceInfoStatus {
    var tint: Color {
        switch self {
        case .ready: .green
        case .warming: .orange
        case .degraded: .orange
        case .failed: .red
        case .stopped: .secondary
        }
    }
}

// MARK: - Server settings

/// Settings saved on the Companion Server and applied by rebuilding it in
/// place. Those an environment variable sets are locked here.
struct CompanionServerSettingsView: View {
    private static let groups = ["modules", "library", "navidrome", "workflows", "discovery", "plugins"]

    @State private var draft: [String: Any?] = [:]
    @State private var isSaving = false
    @State private var isApplying = false
    @State private var isPendingApply = false
    @State private var isConfirmingForce = false

    @Environment(CompanionStore.self) private var companion
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t

    var body: some View {
        WithPerceptionTracking {
            let settings = companion.adminSettings.value
            ThemedForm {
                WithPerceptionTracking {
                    if let settings {
                        ForEach(Self.groups, id: \.self) { group in
                            let rows = settings.settings.filter { $0.group == group }
                            if !rows.isEmpty {
                                Section(t("companion.admin.group.\(group)")) {
                                    ForEach(rows, id: \.key) { setting in
                                        WithPerceptionTracking { row(setting) }
                                    }
                                }
                            }
                        }
                        Section {
                            Button(t("companion.admin.save"), action: save)
                                .disabled(changes.isEmpty || isSaving)
                            if !changes.isEmpty {
                                Button(t("companion.admin.discard")) { reset(settings) }
                            }
                            if settings.canReload {
                                Button(t("companion.admin.apply")) { apply(force: false) }
                                    .disabled(!changes.isEmpty || isApplying)
                            }
                        } footer: {
                            VStack(alignment: .leading, spacing: 6) {
                                if isPendingApply {
                                    Text(t(settings.canReload ? "companion.admin.pendingApply" : "companion.admin.restartToApply"))
                                        .foregroundStyle(Color.accentColor)
                                }
                                Text(t("companion.admin.fixedNote"))
                                Text(fixedLine(settings.fixed))
                            }
                        }
                    }
                }
            }
            .disabled(isSaving || isApplying)
            .loadStates(companion.adminSettings.phase(t), isEmpty: settings == nil) {
                Task { await companion.loadAdminSettings() }
            } empty: {
                EmptyView()
            }
            .navigationTitle(t("companion.admin.title"))
            .task { await companion.loadAdminSettings() }
            .appOnChange(of: companion.adminSettings.value) { if let value = companion.adminSettings.value { reset(value) } }
            .onAppear { if let settings { reset(settings) } }
            .alert(t("companion.admin.forceTitle"), isPresented: $isConfirmingForce) {
                Button(t("companion.admin.apply"), role: .destructive) { apply(force: true) }
                Button(t("generic.cancel"), role: .cancel) {}
            } message: {
                Text(t("companion.admin.forceDescription", count: Int(settings?.activeRuns ?? 0)))
            }
        }
    }

    @ViewBuilder
    private func row(_ setting: CompanionSetting) -> some View {
        let title = label(setting.key)
        let hint = setting.locked
            ? t("companion.admin.lockedBy", ["env": setting.env ?? ""])
            : setting.source == .file ? t("companion.admin.fromFile") : nil
        Group {
            switch setting.type {
            case .boolean:
                Toggle(isOn: Binding(
                    get: { draft[setting.key] as? Bool ?? false },
                    set: { draft.updateValue($0, forKey: setting.key) }
                )) {
                    rowLabel(title, hint: hint, locked: setting.locked)
                }
            case .select:
                Picker(selection: Binding(
                    get: { draft[setting.key] as? String ?? CompanionJSON.string(setting.defaultJson) ?? "" },
                    set: { draft.updateValue($0, forKey: setting.key) }
                )) {
                    ForEach(setting.options, id: \.self) { option in
                        Text(label("\(setting.key)_\(option)", fallback: option)).tag(option)
                    }
                } label: {
                    rowLabel(title, hint: hint, locked: setting.locked)
                }
            case .number:
                LabeledContent {
                    TextField(title, text: Binding(
                        get: { (draft[setting.key] as? Double).map(Self.number) ?? "" },
                        set: { text in
                            let value = Double(text.trimmingCharacters(in: .whitespaces))
                            draft.updateValue(value, forKey: setting.key)
                        }
                    ), prompt: Text(CompanionJSON.number(setting.defaultJson).map(Self.number) ?? ""))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .appNumberField()
                    .frame(maxWidth: 140)
                } label: {
                    rowLabel(title, hint: hint, locked: setting.locked)
                }
            case .secret:
                LabeledContent {
                    SecureField(title, text: Binding(
                        get: { draft[setting.key] as? String ?? "" },
                        set: { draft.updateValue($0, forKey: setting.key) }
                    ), prompt: Text(t(setting.isSet ? "companion.admin.secretSet" : "companion.admin.secretUnset")))
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                } label: {
                    rowLabel(title, hint: hint, locked: setting.locked)
                }
            case .path, .string:
                LabeledContent {
                    HStack(spacing: 6) {
                        TextField(title, text: Binding(
                            get: { draft[setting.key] as? String ?? "" },
                            set: { draft.updateValue($0, forKey: setting.key) }
                        ), prompt: Text(CompanionJSON.string(setting.defaultJson) ?? ""))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .appAutocapitalization(.never)
                        .autocorrectionDisabled()
                        if !setting.locked, setting.source == .app {
                            Button(t("companion.admin.reset")) {
                                draft.updateValue(nil, forKey: setting.key)
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                    }
                } label: {
                    rowLabel(title, hint: hint, locked: setting.locked)
                }
            }
        }
        .disabled(setting.locked)
    }

    private func rowLabel(_ title: String, hint: String?, locked: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(title)
                if locked {
                    Image(systemName: "lock.fill")
                        .font(.caption2)
                        .themeForeground(.mutedForeground)
                        .accessibilityHidden(true)
                }
            }
            if let hint {
                Text(hint)
                    .font(.caption)
                    .themeForeground(.mutedForeground)
            }
        }
    }

    /// `navidrome.url` → `companion.admin.field.navidrome_url`, or the key
    /// itself for a setting this app does not know yet.
    private func label(_ key: String, fallback: String? = nil) -> String {
        let id = "companion.admin.field.\(key.replacingOccurrences(of: ".", with: "_"))"
        let text = t(id)
        return text == id ? (fallback ?? key) : text
    }

    private nonisolated static func number(_ value: Double) -> String {
        value.rounded() == value && abs(value) < 1e15 ? String(Int64(value)) : String(value)
    }

    private func fixedLine(_ fixed: CompanionAdminSettingsFixed) -> String {
        let shell = t(fixed.allowShellSteps ? "companion.status.enabled" : "companion.status.disabled")
        let install = t(fixed.allowPluginInstall ? "companion.status.enabled" : "companion.status.disabled")
        return "\(t("companion.admin.fixed.shell")): \(shell) · \(t("companion.admin.fixed.install")): \(install)"
            + " · \(fixed.host):\(fixed.port) · \(fixed.dataDir)"
    }

    /// The settings that differ from the server's: a secret only when one
    /// was typed, an emptied field as null.
    private var changes: [String: Any?] {
        guard let settings = companion.adminSettings.value else { return [:] }
        var out: [String: Any?] = [:]
        for setting in settings.settings where !setting.locked {
            let value = draft[setting.key] ?? nil
            if setting.type == .secret {
                if let text = value as? String, !text.isEmpty { out.updateValue(text, forKey: setting.key) }
                continue
            }
            let normalized: Any? = (value as? String)?.isEmpty == true ? nil : value
            if !Self.same(normalized, CompanionJSON.value(setting.valueJson)) {
                out.updateValue(normalized, forKey: setting.key)
            }
        }
        return out
    }

    private static func same(_ lhs: Any?, _ rhs: Any?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (left as Bool, right as NSNumber) where CFGetTypeID(right) == CFBooleanGetTypeID():
            left == right.boolValue
        case let (left as Double, right as NSNumber): left == right.doubleValue
        case let (left as String, right as String): left == right
        default: false
        }
    }

    private func reset(_ settings: CompanionAdminSettings) {
        var values: [String: Any?] = [:]
        for setting in settings.settings {
            let value: Any?
            switch setting.type {
            case .secret: value = ""
            case .boolean: value = CompanionJSON.bool(setting.valueJson)
            case .number: value = CompanionJSON.number(setting.valueJson)
            default: value = CompanionJSON.string(setting.valueJson)
            }
            values.updateValue(value, forKey: setting.key)
        }
        draft = values
    }

    private func save() {
        let values = changes
        guard !values.isEmpty else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await companion.saveSettings(values)
                isPendingApply = true
                toasts.success("companion.admin.saved")
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }

    private func apply(force: Bool) {
        guard let settings = companion.adminSettings.value else { return }
        if settings.activeRuns > 0, !force {
            isConfirmingForce = true
            return
        }
        isApplying = true
        Task {
            defer { isApplying = false }
            do {
                try await companion.applySettings(force: force)
                isPendingApply = false
                toasts.success("companion.admin.applied")
            } catch {
                toasts.show(companion: error, t)
            }
        }
    }
}
