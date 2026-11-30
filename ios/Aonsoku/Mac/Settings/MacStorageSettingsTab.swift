import AonsokuKit
import Perception
import SwiftUI

/// Library sync, download concurrency, smart downloads, cache storage pools,
/// Electron desktop import, and the Cache Manager sheet.
struct MacStorageSettingsTab: View {
    @Binding var isShowingCacheManager: Bool

    @State private var pendingClear: ClearTarget?

    @Environment(SettingsStore.self) private var settings
    @Environment(LibrarySyncStore.self) private var sync
    @Environment(DownloadsStore.self) private var downloads
    @Environment(NetworkMonitor.self) private var network
    @Environment(ToastCenter.self) private var toasts
    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale

    private enum ClearTarget: Hashable {
        case source(CacheSource)
        case covers
        case all
    }

    var body: some View {
        WithPerceptionTracking {
            let cache = settings.settings.cache
            MacSettingsForm {
                librarySyncSection(cache)
                downloadsSection(cache.smartRules)
                limitsSection(cache)
                DesktopImportSection()
            }
            .task(id: downloads.revision) {
                await downloads.refreshUsage()
            }
            .sheet(isPresented: $isShowingCacheManager) {
                MacCacheManagerSheet()
            }
            .alert(
                pendingClear.map { clearTitle($0) } ?? "",
                isPresented: isConfirmingClear,
                presenting: pendingClear
            ) { target in
                Button(clearTitle(target), role: .destructive) {
                    clear(target)
                }
                Button(t("generic.cancel"), role: .cancel) {}
            }
        }
    }

    // MARK: - Library sync

    private func librarySyncSection(_ cache: CacheSettings) -> some View {
        Section {
            MacSettingsToggle(
                title: t("settings.storage.sync.coverArt"),
                info: t("settings.storage.sync.coverArtInfo"),
                isOn: settings.binding(\.cache.syncCoverArt)
            )
            Picker(selection: settings.binding(\.cache.coverArtConcurrency)) {
                ForEach(Array(CacheSettings.coverArtConcurrencyRange), id: \.self) { count in
                    Text(count == 1 ? t("settings.storage.sync.coverArtConcurrencyOff") : String(count))
                        .tag(count)
                }
            } label: {
                Text(t("settings.storage.sync.coverArtConcurrency"))
                Text(t("settings.storage.sync.coverArtConcurrencyInfo"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .disabled(!cache.syncCoverArt)

            LabeledContent(t("settings.storage.sync.lastSynced")) {
                HStack(spacing: 10) {
                    if let date = sync.lastSyncedAt {
                        Text(Formatters.relative(date, locale: locale))
                            .foregroundStyle(.secondary)
                    } else {
                        Text(t("settings.storage.sync.never"))
                            .foregroundStyle(.secondary)
                    }
                    if sync.isSyncing {
                        Button(t("settings.storage.sync.cancel"), role: .destructive) {
                            sync.cancel()
                        }
                    } else {
                        Button(t("settings.storage.sync.syncNow")) {
                            sync.syncNow()
                        }
                        .disabled(!network.isOnline)
                    }
                }
            }

            if sync.isSyncing {
                VStack(alignment: .leading, spacing: 6) {
                    Text(SyncPhaseText.text(sync.phase, t, operation: sync.operation) ?? "")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let fraction = sync.phase.fraction {
                        ProgressView(value: fraction)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            } else if case let .failed(message) = sync.phase {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t("settings.storage.sync.phases.error"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.red)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .accessibilityIdentifier("sync.failureDetails")
            }
        } header: {
            Text(t("settings.storage.sync.group"))
        } footer: {
            Text(t("settings.storage.sync.description"))
        }
    }

    // MARK: - Downloads & Smart downloads

    private func downloadsSection(_ rules: SmartDownloadRules) -> some View {
        Section {
            Picker(selection: settings.binding(\.cache.downloadConcurrency)) {
                ForEach(CacheSettings.downloadConcurrencyOptions, id: \.self) { count in
                    Text(String(count)).tag(count)
                }
            } label: {
                Text(t("native.settings.downloadConcurrency.label"))
                Text(t("native.settings.downloadConcurrency.info"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Toggle(t("settings.storage.smart.enabled"), isOn: settings.binding(\.cache.smartRules.enabled))
            Toggle(t("settings.storage.smart.rule.favoriteSongs"), isOn: settings.binding(\.cache.smartRules.favoriteSongs))
                .disabled(!rules.enabled)
            Toggle(t("settings.storage.smart.rule.favoritePlaylists"), isOn: settings.binding(\.cache.smartRules.favoritePlaylists))
                .disabled(!rules.enabled)
        } header: {
            Text(t("settings.storage.smart.group"))
        } footer: {
            Text(t("settings.storage.smart.description"))
        }
    }

    // MARK: - Cache limits

    private func limitsSection(_ cache: CacheSettings) -> some View {
        let usage = downloads.usage
        return Section {
            MacPoolRow(
                title: t(CacheSource.explicit.labelKey),
                description: t(CacheSource.explicit.descriptionKey),
                usage: usage.explicit,
                entries: t("settings.storage.limits.songEntries", ["count": String(usage.explicit.count)])
            ) {
                pendingClear = .source(.explicit)
            }
            MacPoolRow(
                title: t(CacheSource.smart.labelKey),
                description: t(CacheSource.smart.descriptionKey),
                usage: usage.smart,
                entries: t("settings.storage.limits.songEntries", ["count": String(usage.smart.count)])
            ) {
                pendingClear = .source(.smart)
            }
            MacPoolRow(
                title: t(CacheSource.lru.labelKey),
                description: t(CacheSource.lru.descriptionKey),
                usage: usage.lru,
                entries: t("settings.storage.limits.songEntries", ["count": String(usage.lru.count)]),
                quota: settings.binding(\.cache.lruQuota)
            ) {
                pendingClear = .source(.lru)
            }
            MacPoolRow(
                title: t("settings.storage.limits.pool.assets.label"),
                description: t("settings.storage.limits.pool.assets.description"),
                usage: usage.assets,
                entries: t("settings.storage.limits.imageEntries", ["count": String(usage.assets.count)]),
                quota: settings.binding(\.cache.assetsQuota),
                allowsEmptyClear: true
            ) {
                pendingClear = .covers
            }
            HStack {
                Button(t("native.mac.settings.manageCache")) {
                    isShowingCacheManager = true
                }
                Spacer()
                Button(t("settings.storage.limits.clearAll"), role: .destructive) {
                    pendingClear = .all
                }
            }
        } header: {
            Text(t("settings.storage.limits.group"))
        } footer: {
            Text(t("settings.storage.limits.description"))
        }
    }

    private var isConfirmingClear: Binding<Bool> {
        Binding(
            get: { pendingClear != nil },
            set: { if !$0 { pendingClear = nil } }
        )
    }

    private func clearTitle(_ target: ClearTarget) -> String {
        switch target {
        case let .source(source):
            "\(t("settings.storage.limits.clearAudio")) · \(t(source.labelKey))"
        case .covers:
            "\(t("settings.storage.limits.clearCovers")) · \(t("settings.storage.limits.pool.assets.label"))"
        case .all:
            t("settings.storage.limits.clearAll")
        }
    }

    private func clear(_ target: ClearTarget) {
        pendingClear = nil
        Task {
            switch target {
            case let .source(source):
                await downloads.clear(source: source)
            case .covers:
                await downloads.clearAssets()
            case .all:
                for source in CacheSource.allCases {
                    await downloads.clear(source: source)
                }
                await downloads.clearAssets()
            }
            await downloads.refreshUsage()
            toasts.success(target == .all ? "settings.storage.limits.clearAll" : "settings.storage.limits.clearAudio")
        }
    }
}

private struct MacPoolRow: View {
    let title: String
    let description: String
    let usage: CachePoolUsage
    let entries: String
    var quota: Binding<Int64>?
    var allowsEmptyClear = false
    let clear: () -> Void

    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale

    var body: some View {
        WithPerceptionTracking {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.body.weight(.medium))
                        Text(description)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    Text("\(Formatters.cacheSize(usage.sizeBytes, locale: locale)) · \(entries)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Button(t("settings.storage.limits.clearAudio"), role: .destructive, action: clear)
                        .disabled(usage.count == 0 && !allowsEmptyClear)
                }
                if let quota {
                    Picker(t("settings.storage.limits.quota"), selection: quota) {
                        ForEach(CacheSettings.quotaOptions, id: \.self) { option in
                            Text(option == 0 ? t("settings.storage.limits.unlimited") : Formatters.cacheSize(option, locale: locale))
                                .tag(option)
                        }
                    }
                    .controlSize(.small)
                } else {
                    LabeledContent(t("settings.storage.limits.quota"), value: t("settings.storage.limits.unlimited"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
        }
    }
}

// MARK: - Cache Manager Sheet

private struct MacCacheManagerSheet: View {
    @State private var filter = CacheFilter.all
    @State private var query = ""
    @State private var items: [CachedItem] = []
    @State private var phase = LoadPhase.idle
    @State private var pendingDeletion: CachedItem?

    @Environment(DownloadsStore.self) private var downloads
    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        WithPerceptionTracking {
            let visible = filteredItems
            VStack(spacing: 0) {
                header
                Divider()
                content(visible)
                Divider()
                footer(visible)
            }
            .frame(width: 560, height: 460)
            .background {
                Button("") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .hidden()
            }
            .task(id: LoadKey(filter: filter, revision: downloads.revision)) {
                await load()
            }
            .alert(
                t("settings.storage.cacheManager.confirmDelete.title"),
                isPresented: isConfirmingDeletion,
                presenting: pendingDeletion
            ) { item in
                Button(t("settings.storage.cacheManager.list.delete"), role: .destructive) {
                    delete(item)
                }
                Button(t("generic.cancel"), role: .cancel) {}
            } message: { item in
                Text(t("settings.storage.cacheManager.confirmDelete.description", ["name": item.name]))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(t("settings.storage.cacheManager.group"))
                .font(.headline)
            Spacer()
            Picker(t("album.list.filter.label"), selection: $filter) {
                ForEach(CacheFilter.allCases) { option in
                    Text(t(option.labelKey))
                        .tag(option)
                }
            }
            .labelsHidden()
            .frame(width: 130)
            MacSearchField(text: $query, prompt: t("native.mac.debug.filter"))
                .frame(width: 180, height: 26)
                .background(.quaternary.opacity(0.6), in: .capsule)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func content(_ visible: [CachedItem]) -> some View {
        if phase == .loading && items.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if visible.isEmpty {
            EmptyStateView(
                title: t("settings.storage.cacheManager.list.empty"),
                systemImage: "internaldrive"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(visible) { item in
                MacCachedItemRow(item: item) {
                    pendingDeletion = item
                }
                .contextMenu {
                    Button(role: .destructive) {
                        pendingDeletion = item
                    } label: {
                        Label(t("settings.storage.cacheManager.list.delete"), systemImage: "trash")
                    }
                }
            }
            .listStyle(.inset)
        }
    }

    private func footer(_ visible: [CachedItem]) -> some View {
        let totalBytes = visible.reduce(0) { $0 + $1.sizeBytes }
        return HStack {
            Text(t(
                "settings.storage.cacheManager.list.total",
                [
                    "count": Formatters.number(visible.count, locale: locale),
                    "size": Formatters.cacheSize(totalBytes, locale: locale),
                ]
            ))
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            Spacer()
            Button(t("native.mac.sidebar.done")) {
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var filteredItems: [CachedItem] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return items }
        return items.filter { item in
            item.name.lowercased().contains(needle)
                || (item.subtitle?.lowercased().contains(needle) ?? false)
        }
    }

    private struct LoadKey: Equatable {
        var filter: CacheFilter
        var revision: Int
    }

    private func load() async {
        if items.isEmpty {
            phase = .loading
        }
        items = await downloads.items(filter: filter)
        phase = .loaded
    }

    private var isConfirmingDeletion: Binding<Bool> {
        Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        )
    }

    private func delete(_ item: CachedItem) {
        pendingDeletion = nil
        items.removeAll { $0.id == item.id }
        Task { await downloads.delete([item]) }
    }
}

private struct MacCachedItemRow: View {
    let item: CachedItem
    let onDelete: () -> Void

    @Environment(Localizer.self) private var t
    @Environment(\.locale) private var locale
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .lineLimit(1)
                if let subtitle = item.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if item.removedFromServer {
                        Label(t("settings.storage.cacheManager.list.removedFromServer"), systemImage: "exclamationmark.icloud")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            Spacer(minLength: 8)
            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .foregroundStyle(isHovered ? .red : .secondary)
            }
            .buttonStyle(.borderless)
            .help(t("settings.storage.cacheManager.list.delete"))
            .accessibilityLabel(t("settings.storage.cacheManager.list.delete"))
        }
        .padding(.vertical, 2)
        .onHover { isHovered = $0 }
    }

    private var symbol: String {
        switch item.type {
        case .audio: "music.note"
        case .cover: "photo"
        case .album: "square.stack"
        case .playlist: "music.note.list"
        }
    }

    private var details: String {
        var parts = [t(item.type.labelKey), t(item.source.labelKey)]
        if item.sizeBytes > 0 {
            parts.append(Formatters.cacheSize(item.sizeBytes, locale: locale))
        }
        parts.append(Formatters.relative(item.cachedAt, locale: locale))
        return parts.joined(separator: " · ")
    }
}
