import AonsokuCoreGenerated
import Foundation
import Perception

/// Something the Companion screens load: its value, whether a load is under
/// way, and why the last one failed.
public struct CompanionLoad<Value: Sendable & Equatable>: Equatable, Sendable {
    public var value: Value?
    public var isLoading = false
    public var failure: CompanionFailure?

    public init() {}
}

/// A folder of the Companion Server's music folder, or with `query` the
/// entries below it whose names contain it.
public struct CompanionFolderQuery: Hashable, Sendable {
    /// Relative to the music folder, without a leading or trailing slash;
    /// empty for the music folder itself.
    public let path: String
    public let query: String?

    public init(path: String, query: String? = nil) {
        self.path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let text = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.query = text.isEmpty ? nil : text
    }
}

/// One line a run step printed.
public struct CompanionLogLine: Identifiable, Equatable, Sendable {
    public let id: Int
    public let stepId: String
    public let isError: Bool
    public let line: String
}

/// The Companion Server, over the core's `Companion.*` RPCs: the connection,
/// what the server offers, discovery, runs (followed live with `watchRun`),
/// library files and the admin pages (server settings, workflow files and
/// plugins). The core owns every request and the token; this store only
/// builds media URLs from the token the core keeps in the Keychain, for the
/// Companion screens and preview artwork (`CompanionPreviewArtwork`).
/// Previews play through the core's Queue and Playback RPCs, which build
/// their stream URLs themselves (`CompanionPreviewSong`).
///
/// The connection belongs to the device, not to the signed-in account.
@MainActor
@Perceptible
public final class CompanionStore {
    public enum Status: Equatable, Sendable {
        case notConfigured
        case checking
        case connected
        case failed(CompanionFailure)
    }

    public private(set) var connection: CompanionConnectionInfo?
    public private(set) var capabilities: CompanionCapabilities?
    public private(set) var status: Status = .notConfigured

    public private(set) var search = CompanionLoad<CompanionSearch>()
    /// Explore's landing: every provider's feeds as sections.
    public private(set) var explore = CompanionLoad<CompanionExplore>()
    /// Every provider's stations, for Explore's Stations shelf.
    public private(set) var stations = CompanionLoad<CompanionStations>()
    @PerceptionIgnored private var exploreLoadedAt: Date?
    public private(set) var workflows = CompanionLoad<CompanionWorkflowList>()
    public private(set) var runs = CompanionLoad<[CompanionRun]>()
    public private(set) var runsCursor: String?
    /// Runs open on screen, kept current by `follow(runId:)`.
    public private(set) var liveRuns: [String: CompanionRun] = [:]
    public private(set) var runFailures: [String: CompanionFailure] = [:]
    public private(set) var runLogs: [String: [CompanionLogLine]] = [:]
    /// The music folder's listings by folder and search, kept for the
    /// session (`loadFolder`).
    public private(set) var folders: [CompanionFolderQuery: CompanionLoad<CompanionLibraryListing>] = [:]
    public private(set) var services = CompanionLoad<[CompanionServiceInfo]>()
    public private(set) var adminSettings = CompanionLoad<CompanionAdminSettings>()
    public private(set) var plugins = CompanionLoad<CompanionPluginList>()
    /// The workflow files on the server, presets first, for the admin pages.
    public private(set) var workflowFiles = CompanionLoad<CompanionWorkflowFileList>()

    /// The library's copies of the songs the server named, by ID
    /// (`librarySong(for:)`).
    var librarySongs: [String: Song] = [:]
    /// Library songs last looked up for the play history, with their titles.
    @PerceptionIgnored var copiesAskedFor: [String: String] = [:]
    /// What is being added to the library and what was added lately.
    var acquisitions: [CompanionAcquisition] = []
    /// Items whose request is on its way to the server.
    var addsUnderWay: Set<String> = []
    /// Counts the times something added reached the library, for pages to
    /// ask the server again what the library has.
    public internal(set) var libraryArrivals = 0

    /// A server address is saved on this device.
    public var isConfigured: Bool { connection?.url != nil }
    public var isConnected: Bool { status == .connected }
    /// Installed plugins with an update, from the server's own check.
    public var pluginUpdateCount: Int { Int(capabilities?.admin?.pluginUpdates ?? 0) }

    @PerceptionIgnored private let client: @Sendable () async throws -> CompanionClient
    @PerceptionIgnored private let storage: @Sendable () async throws -> any CoreSecureStorage
    @PerceptionIgnored private let network: NetworkService
    @PerceptionIgnored let toasts: ToastCenter
    /// Reads library songs by ID; set by `AppModel`.
    @PerceptionIgnored var loadLibrarySongs: (@Sendable ([String]) async throws -> [Song])?
    /// Something added has reached the library, which then needs a sync.
    @PerceptionIgnored var libraryArrived: (() -> Void)?
    /// The items last seen; nil before the connection's first list.
    @PerceptionIgnored var knownAcquisitions: [String: CompanionAcquisition]?
    /// Added or tried again on this device, so only it reports their problems.
    @PerceptionIgnored var addsStartedHere: Set<String> = []
    @PerceptionIgnored var acquisitionEdits = 0
    @PerceptionIgnored var acquisitionPoll: Task<Void, Never>?
    /// Looks for the added songs the server cannot find by itself, and what
    /// it looks for.
    @PerceptionIgnored var addedSongsSearch: (pending: [String: Int], task: Task<Void, Never>)?
    /// The server address and token, for media URLs only. Never logged,
    /// persisted by this store or handed to other surfaces.
    @PerceptionIgnored private var credential: (url: URL, token: String?)?
    @PerceptionIgnored var generation: UInt64 = 0
    @PerceptionIgnored private var openRuns: [String: Int] = [:]
    @PerceptionIgnored private var watchers: [String: Task<Void, Never>] = [:]
    @PerceptionIgnored private var nextLogID = 0
    @PerceptionIgnored private let artwork = NSCache<NSString, NSData>()
    /// File rows' tags and format by path, with the version they describe.
    @PerceptionIgnored private var fileSummaries: [String: (modifiedAt: String, metadata: CompanionFileMetadata?)] = [:]
    @PerceptionIgnored private var summarySlots = 3

    init(
        client: @escaping @Sendable () async throws -> CompanionClient,
        storage: @escaping @Sendable () async throws -> any CoreSecureStorage,
        network: NetworkService = .shared,
        toasts: ToastCenter
    ) {
        self.client = client
        self.storage = storage
        self.network = network
        self.toasts = toasts
    }

    // MARK: Connection

    /// Reads the saved connection and checks the server.
    public func start() {
        Task { await refresh() }
    }

    /// Clears what was loaded for the account (the connection stays: it
    /// belongs to the device) and stops following runs.
    public func reset() {
        generation &+= 1
        for watcher in watchers.values { watcher.cancel() }
        watchers = [:]
        clearLoadedState()
    }

    public func refresh() async {
        let current = generation
        do {
            let info = try await client().connection()
            guard current == generation else { return }
            connection = info
            try await loadCredential(info)
            guard info.url != nil else {
                status = .notConfigured
                capabilities = nil
                return
            }
            if capabilities == nil { status = .checking }
            let capabilities = try await client().capabilities()
            guard current == generation else { return }
            self.capabilities = capabilities
            status = capabilities.auth.required && capabilities.auth.authenticated == false
                ? .failed(CompanionFailure(code: "UNAUTHORIZED", message: "Unauthorized", status: 401))
                : .connected
            Task { await loadAcquisitions() }
        } catch {
            guard current == generation else { return }
            let failure = CompanionFailure(error)
            guard !failure.isCancellation else { return }
            status = isConfigured ? .failed(failure) : .notConfigured
        }
    }

    /// Saves a server (and token; nil keeps the saved one) and checks it.
    public func connect(url: String, token: String?) async throws {
        do {
            generation &+= 1
            for watcher in watchers.values { watcher.cancel() }
            watchers = [:]
            clearLoadedState()
            let info = try await client().setConnection(.init(token: token, url: url))
            connection = info
            capabilities = nil
            try await loadCredential(info)
            await refresh()
        } catch {
            throw CompanionFailure(error)
        }
    }

    public func disconnect() async throws {
        do {
            generation &+= 1
            for watcher in watchers.values { watcher.cancel() }
            watchers = [:]
            try await client().clearConnection()
            connection = CompanionConnectionInfo(credentialKey: connection?.credentialKey ?? "", hasToken: false, url: nil)
            credential = nil
            capabilities = nil
            status = .notConfigured
            clearLoadedState()
        } catch {
            throw CompanionFailure(error)
        }
    }

    private func clearLoadedState() {
        search = .init()
        explore = .init()
        exploreLoadedAt = nil
        stations = .init()
        workflows = .init()
        runs = .init()
        runsCursor = nil
        liveRuns = [:]
        runFailures = [:]
        runLogs = [:]
        folders = [:]
        fileSummaries = [:]
        services = .init()
        adminSettings = .init()
        plugins = .init()
        workflowFiles = .init()
        librarySongs = [:]
        copiesAskedFor = [:]
        acquisitionPoll?.cancel()
        acquisitionPoll = nil
        acquisitions = []
        addedSongsSearch?.task.cancel()
        addedSongsSearch = nil
        knownAcquisitions = nil
        addsUnderWay = []
        addsStartedHere = []
        artwork.removeAllObjects()
    }

    private func loadCredential(_ info: CompanionConnectionInfo) async throws {
        guard info.url != nil, let json = try await storage().get(info.credentialKey),
              let data = json.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = object["url"] as? String, let url = URL(string: text) else {
            credential = nil
            return
        }
        credential = (url, object["token"] as? String)
    }

    /// An absolute URL for a media or artwork path the server returned.
    /// Players and image loaders cannot send headers, so the token rides in
    /// `?token=` (the server redacts it from its logs), and only on the
    /// server's own origin. Such URLs stay in the Companion screens and the
    /// artwork loads: never in the queue, history, logs or system media.
    public func mediaURL(_ path: String?) -> URL? {
        guard let path, !path.isEmpty, let credential else { return nil }
        let base = credential.url.absoluteString.hasSuffix("/")
            ? credential.url : credential.url.appendingPathComponent("")
        guard let resolved = URL(string: path, relativeTo: base)?.absoluteURL,
              var components = URLComponents(url: resolved, resolvingAgainstBaseURL: true) else { return nil }
        let sameOrigin = components.scheme?.lowercased() == base.scheme?.lowercased()
            && components.host?.lowercased() == base.host?.lowercased() && components.port == base.port
        if sameOrigin, let token = credential.token, !token.isEmpty {
            var items = (components.queryItems ?? []).filter { $0.name != "token" }
            items.append(URLQueryItem(name: "token", value: token))
            components.queryItems = items
        }
        return components.url
    }

    /// Cover art for a result, artifact, file or preview song, through the
    /// app's network route (Tailscale included). Kept in memory for the
    /// session, keyed by the path, never by the URL with its token.
    public func artworkData(_ path: String?) async -> Data? {
        // A preview queue restored at launch can ask before `refresh()` ran.
        if credential == nil, connection == nil, let info = try? await client().connection() {
            try? await loadCredential(info)
        }
        guard let url = mediaURL(path) else { return nil }
        let key = (path ?? "") as NSString
        if let cached = artwork.object(forKey: key) { return cached as Data }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        guard let (data, response) = try? await network.client(for: .artwork).data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
        artwork.setObject(data as NSData, forKey: key)
        return data
    }

    // MARK: Discovery

    public func search(query: String, type: CompanionDiscoveryType, providers: [String]) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            search = .init()
            return
        }
        await load(\.search) { try await $0.search(.init(limit: nil, providers: providers, query: trimmed, type: type)) }
        findLibrarySongs(search.value?.results ?? [])
    }

    public func clearSearch() { search = .init() }

    /// Something was added, so the landing's marks are out of date.
    func expireExplore() { exploreLoadedAt = nil }

    /// Loads Explore's landing unless it is under 15 minutes old, or
    /// whatever its age with `refresh`, which also skips the server's cache.
    public func loadExplore(refresh: Bool = false) async {
        if !refresh, explore.value != nil, let loaded = exploreLoadedAt,
           Date().timeIntervalSince(loaded) < 15 * 60 {
            return
        }
        await load(\.explore) { try await $0.explore(.init(refresh: refresh)) }
        if explore.failure == nil, explore.value != nil { exploreLoadedAt = Date() }
        findLibrarySongs(explore.value?.sections.flatMap(\.items) ?? [])
    }

    /// Loads the stations unless they are loaded, or again with `refresh`.
    public func loadStations(refresh: Bool = false) async {
        if !refresh, stations.value != nil { return }
        await load(\.stations) { try await $0.stations(.init(refresh: refresh)) }
    }

    /// The next tracks of a station; `CompanionStationStore` plays them.
    public func stationNext(_ payload: CompanionStationNextPayload) async throws -> CompanionStationNext {
        try await call { try await $0.stationNext(payload) }
    }

    /// A page of a section's See all, from its `more` or a later cursor.
    public func feedPage(_ more: CompanionSectionMore, cursor: String? = nil) async throws -> CompanionFeedPage {
        let payload = CompanionFeedPayload(
            cursor: cursor ?? more.cursor, feed: more.feed, limit: nil, provider: more.provider
        )
        let page = try await call { try await $0.feed(payload) }
        findLibrarySongs(page.sections.flatMap(\.items))
        return page
    }

    /// A provider's album, artist or playlist page.
    public func itemPage(provider: String, kind: CompanionLookupKind, externalId: String) async throws
        -> CompanionItemPage {
        let payload = CompanionItemPayload(externalId: externalId, kind: kind, provider: provider)
        let page = try await call { try await $0.item(payload) }
        findLibrarySongs(page.sections.flatMap(\.items))
        return page
    }

    public func loadServices() async {
        await load(\.services) { try await $0.services() }
    }

    public func warmUp(serviceId: String) async throws {
        let service = try await call { try await $0.warmupService(.init(serviceId: serviceId)) }
        if var list = services.value, let index = list.firstIndex(where: { $0.id == service.id }) {
            list[index] = service
            services.value = list
        }
    }

    // MARK: Workflows and runs

    public func loadWorkflows() async {
        await load(\.workflows) { try await $0.workflows() }
    }

    /// Starts a workflow and follows the run until it needs the user.
    public func startRun(workflowId: String, inputs: [String: Any?]) async throws -> CompanionRun {
        let run = try await call {
            try await $0.triggerRun(.init(inputsJson: CompanionJSON.object(inputs), workflowId: workflowId))
        }
        upsert(run)
        watchUntilSettled(run)
        return run
    }

    public func loadRuns() async {
        let current = generation
        runs.isLoading = true
        do {
            let page = try await call { try await $0.runs(.init(cursor: nil, limit: 30)) }
            guard current == generation else { return }
            runs.value = page.runs
            runsCursor = page.nextCursor
            runs.failure = nil
        } catch {
            guard current == generation else { return }
            let failure = CompanionFailure(error)
            if !failure.isCancellation { runs.failure = failure }
        }
        runs.isLoading = false
    }

    public func loadMoreRuns() async {
        guard let cursor = runsCursor, !runs.isLoading else { return }
        let current = generation
        runs.isLoading = true
        defer { runs.isLoading = false }
        guard let page = try? await call({ try await $0.runs(.init(cursor: cursor, limit: 30)) }),
              current == generation else { return }
        let known = Set((runs.value ?? []).map(\.id))
        runs.value = (runs.value ?? []) + page.runs.filter { !known.contains($0.id) }
        runsCursor = page.nextCursor
    }

    /// Keeps `liveRuns[runId]` and its log current while the run's page is
    /// open; returns when the calling task is cancelled.
    public func follow(runId: String) async {
        openRuns[runId, default: 0] += 1
        defer {
            openRuns[runId, default: 1] -= 1
            if openRuns[runId] == 0 { openRuns[runId] = nil }
        }
        runLogs[runId] = []
        do {
            let run = try await call { try await $0.run(.init(runId: runId)) }
            apply(run)
            runFailures[runId] = nil
            let updates = try await client().watchRun(.init(runId: runId))
            for try await update in updates {
                try Task.checkCancellation()
                switch update {
                case let .run(run):
                    apply(run)
                case let .log(line, stepId, stream, _):
                    nextLogID += 1
                    var lines = runLogs[runId] ?? []
                    lines.append(.init(id: nextLogID, stepId: stepId, isError: stream == .stderr, line: line))
                    if lines.count > 2_000 { lines.removeFirst(lines.count - 2_000) }
                    runLogs[runId] = lines
                }
            }
        } catch {
            let failure = CompanionFailure(error)
            if !failure.isCancellation, !Task.isCancelled { runFailures[runId] = failure }
        }
    }

    public func reloadRun(_ runId: String) async {
        do {
            apply(try await call { try await $0.run(.init(runId: runId)) })
            runFailures[runId] = nil
        } catch {
            let failure = CompanionFailure(error)
            if !failure.isCancellation { runFailures[runId] = failure }
        }
    }

    public func cancelRun(_ runId: String) async throws {
        apply(try await call { try await $0.cancelRun(.init(runId: runId)) })
    }

    public func retryRun(_ runId: String) async throws {
        let run = try await call { try await $0.retryRun(.init(runId: runId)) }
        apply(run)
        watchUntilSettled(run)
    }

    public func deleteRun(_ runId: String) async throws {
        try await call { try await $0.deleteRun(.init(runId: runId)) }
        liveRuns[runId] = nil
        runLogs[runId] = nil
        runs.value?.removeAll { $0.id == runId }
    }

    public func updateArtifact(runId: String, artifactId: String, metadata: [String: Any?]) async throws {
        let artifact = try await call {
            try await $0.updateArtifact(.init(
                artifactId: artifactId, metadataJson: CompanionJSON.object(metadata), runId: runId
            ))
        }
        await reloadRun(runId)
        _ = artifact as CompanionArtifact
    }

    /// Imports the chosen staged tracks (nil: all of them) into the library.
    public func commitRun(
        _ runId: String, artifactIds: [String]?, onDuplicate: CompanionDuplicatePolicy
    ) async throws -> CompanionCommitResult {
        let result = try await call {
            try await $0.commitRun(.init(artifactIds: artifactIds, onDuplicate: onDuplicate, runId: runId))
        }
        await reloadRun(runId)
        return result
    }

    private func apply(_ run: CompanionRun) {
        liveRuns[run.id] = run
        upsert(run)
    }

    private func upsert(_ run: CompanionRun) {
        guard var list = runs.value else { return }
        if let index = list.firstIndex(where: { $0.id == run.id }) {
            list[index] = run
        } else {
            list.insert(run, at: 0)
        }
        runs.value = list
    }

    /// Follows a run started here in the background and says when it needs
    /// review, finished or failed, unless its page is open.
    private func watchUntilSettled(_ run: CompanionRun) {
        guard run.status.isActive, watchers[run.id] == nil else { return }
        let runId = run.id
        let current = generation
        let client = client
        watchers[runId] = Task { [weak self] in
            var last: CompanionRun?
            if let updates = try? await client().watchRun(.init(runId: runId)) {
                do {
                    for try await update in updates {
                        guard case let .run(run) = update else { continue }
                        last = run
                        if !run.status.isActive { break }
                    }
                } catch {}
            }
            guard let self, current == generation else { return }
            watchers[runId] = nil
            guard let last, !last.status.isActive else { return }
            upsert(last)
            announce(last)
        }
    }

    private func announce(_ run: CompanionRun) {
        guard openRuns[run.id] == nil else { return }
        let name = run.workflowName
        switch run.status {
        case .awaitingReview:
            toasts.show(.key("companion.notify.review", ["name": name]), style: .info)
        case .completed:
            toasts.show(.key("companion.notify.completed", ["name": name]), style: .success)
        case .failed:
            toasts.show(
                .key("companion.notify.failed", ["name": name, "message": run.error?.message ?? ""]), style: .error
            )
        default:
            break
        }
    }

    // MARK: Library files

    /// A folder's listing, as last loaded; empty before its first load.
    public func folder(_ query: CompanionFolderQuery) -> CompanionLoad<CompanionLibraryListing> {
        folders[query] ?? .init()
    }

    /// Loads a folder, or a name search below it. The last listing stays
    /// while it reloads, so a folder opened again shows at once.
    public func loadFolder(_ query: CompanionFolderQuery) async {
        let current = generation
        folders[query, default: .init()].isLoading = true
        let limit = Int64(Self.folderLimit)
        do {
            let listing = try await call {
                try await $0.libraryFiles(.init(limit: limit, path: query.path, query: query.query))
            }
            guard current == generation else { return }
            folders[query, default: .init()].value = listing
            folders[query]?.failure = nil
        } catch {
            guard current == generation else { return }
            let failure = CompanionFailure(error)
            if !failure.isCancellation { folders[query, default: .init()].failure = failure }
        }
        folders[query]?.isLoading = false
        trimFolders(keeping: query)
    }

    /// The most entries one listing holds; the core cannot ask for more.
    public nonisolated static let folderLimit = 500

    /// Keeps the listings to a few dozen, searches going first.
    private func trimFolders(keeping query: CompanionFolderQuery) {
        let limit = 40
        guard folders.count > limit else { return }
        let searches = folders.keys.filter { $0.query != nil && $0 != query }
        for key in searches.prefix(folders.count - limit) { folders[key] = nil }
        let others = folders.keys.filter { $0 != query }
        for key in others.prefix(max(0, folders.count - limit)) { folders[key] = nil }
    }

    /// Takes entries out of every listing at once, before the server is
    /// asked again.
    private func dropEntries(_ paths: Set<String>) {
        for (key, load) in folders {
            guard let listing = load.value, listing.rpcEntries.contains(where: { paths.contains($0.path) }) else {
                continue
            }
            let entries = listing.rpcEntries.filter { !paths.contains($0.path) }
            let removed = Int64(listing.rpcEntries.count - entries.count)
            folders[key]?.value = CompanionLibraryListing(
                rpcEntries: entries, path: listing.path, total: max(0, listing.total - removed)
            )
        }
    }

    public func fileMetadata(_ path: String) async throws -> CompanionFileMetadata {
        try await call { try await $0.fileMetadata(.init(path: path)) }
    }

    /// A file's tags and format as a row last read them, while the file is
    /// unchanged (`modifiedAt`).
    public func cachedFileSummary(_ path: String, modifiedAt: String) -> CompanionFileMetadata? {
        guard let cached = fileSummaries[path], cached.modifiedAt == modifiedAt else { return nil }
        return cached.metadata
    }

    /// Reads a file's tags and format for its row, once for each version of
    /// the file and a few files at a time: the server starts a process for
    /// each. Nil when they cannot be read or the row went away first.
    public func fileSummary(_ path: String, modifiedAt: String) async -> CompanionFileMetadata? {
        if let cached = fileSummaries[path], cached.modifiedAt == modifiedAt { return cached.metadata }
        do {
            while summarySlots == 0 { try await Task.sleep(for: .milliseconds(60)) }
        } catch {
            return nil
        }
        if let cached = fileSummaries[path], cached.modifiedAt == modifiedAt { return cached.metadata }
        summarySlots -= 1
        defer { summarySlots += 1 }
        let current = generation
        do {
            let metadata = try await call { try await $0.fileMetadata(.init(path: path)) }
            guard current == generation else { return nil }
            fileSummaries[path] = (modifiedAt, metadata)
            return metadata
        } catch {
            // The server's answer stands until the file changes; a failure
            // on the way there may pass.
            let failure = CompanionFailure(error)
            if current == generation, failure.status >= 400 { fileSummaries[path] = (modifiedAt, nil) }
            return nil
        }
    }

    /// Saves tags (and `lyrics`/`lrc` text) for a file.
    public func updateFile(_ path: String, changes: [String: Any?]) async throws -> CompanionFileUpdateResult {
        let result = try await call {
            try await $0.updateFile(.init(changesJson: CompanionJSON.object(changes), path: path))
        }
        fileSummaries[path] = nil
        return result
    }

    /// Moves or renames a file or folder; the server makes the folders on
    /// the way to `to`.
    public func moveFile(from: String, to: String) async throws -> CompanionMoveResult {
        let result = try await call { try await $0.moveFile(.init(from: from, to: to)) }
        dropEntries([from])
        fileSummaries[from] = nil
        return result
    }

    public func trashFile(_ path: String) async throws -> CompanionTrashResult {
        let result = try await call { try await $0.trashFile(.init(path: path)) }
        dropEntries([path])
        fileSummaries[path] = nil
        return result
    }

    public func scanLibrary() async throws -> CompanionScanResult {
        try await call { try await $0.scanLibrary() }
    }

    // MARK: Server settings

    public func loadAdminSettings() async {
        await load(\.adminSettings) { try await $0.adminSettings() }
    }

    /// `values` maps setting keys to their new value; nil resets one.
    public func saveSettings(_ values: [String: Any?]) async throws {
        adminSettings.value = try await call {
            try await $0.saveSettings(.init(valuesJson: CompanionJSON.object(values)))
        }
    }

    /// Restarts the server's modules with the saved settings. Without
    /// `force` the server refuses while runs are in progress.
    public func applySettings(force: Bool) async throws {
        try await call { try await $0.reload(.init(force: force)) }
        await loadAdminSettings()
        await refresh()
    }

    // MARK: Workflow files

    public func loadWorkflowFiles() async {
        await load(\.workflowFiles) { try await $0.adminWorkflows() }
    }

    /// One file with its text.
    public func workflowFile(source: CompanionWorkflowSource, file: String) async throws -> CompanionWorkflowText {
        try await call { try await $0.adminWorkflow(.init(file: file, source: source)) }
    }

    /// Checks YAML without saving it. `file` is the custom file it belongs
    /// to, so that file's own id is not reported as taken.
    public func validateWorkflow(yaml: String, file: String?) async throws -> CompanionWorkflowCheck {
        try await call { try await $0.validateWorkflow(.init(file: file, yaml: yaml)) }
    }

    /// Writes a custom file exactly as typed, creating it when it is new.
    /// Without `force` the server refuses (`WORKFLOW_BUSY`) while runs of a
    /// workflow it changes are waiting or running.
    public func saveWorkflow(file: String, yaml: String, force: Bool) async throws -> CompanionWorkflowText {
        let saved = try await call { try await $0.saveWorkflow(.init(file: file, force: force, yaml: yaml)) }
        await workflowFilesChanged()
        return saved
    }

    /// Removes a custom file; a preset it replaced is in effect again.
    public func deleteWorkflow(file: String, force: Bool) async throws -> CompanionWorkflowRemoved {
        let removed = try await call { try await $0.deleteWorkflow(.init(file: file, force: force)) }
        await workflowFilesChanged()
        return removed
    }

    /// The files, and the workflows runs start from once they were loaded.
    private func workflowFilesChanged() async {
        await loadWorkflowFiles()
        if workflows.value != nil { await loadWorkflows() }
    }

    // MARK: Plugins

    public func loadPlugins() async {
        await load(\.plugins) { try await $0.plugins() }
    }

    private func pluginsChanged() async {
        await loadPlugins()
        await refresh()
    }

    private func replace(_ plugin: CompanionPlugin) {
        guard var list = plugins.value, let index = list.plugins.firstIndex(where: { $0.id == plugin.id }) else { return }
        var items = list.plugins
        items[index] = plugin
        list = CompanionPluginList(
            autoUpdate: list.autoUpdate, errors: list.errors, githubToken: list.githubToken,
            installAllowed: list.installAllowed, maxArchiveBytes: list.maxArchiveBytes, plugins: items,
            updatesCheckedAt: list.updatesCheckedAt
        )
        plugins.value = list
    }

    public func githubReleases(repository: String, refresh: Bool = false) async throws -> CompanionGitHubReleases {
        try await call { try await $0.githubReleases(.init(refresh: refresh, repository: repository)) }
    }

    public func installFromGitHub(
        repository: String, version: String?, prerelease: Bool, subdir: String?, replace: Bool, force: Bool
    ) async throws -> CompanionPluginInstall {
        let installed = try await call {
            try await $0.installPluginFromGitHub(.init(
                force: force, prerelease: prerelease, replace: replace, repo: repository,
                subdir: subdir?.isEmpty == false ? subdir : nil, version: version
            ))
        }
        await pluginsChanged()
        return installed
    }

    /// Installs an archive the user picked. The file is copied into the
    /// app's temporary folder first, the only place the upload port reads.
    public func installArchive(at source: URL, replace: Bool, force: Bool) async throws -> CompanionPluginInstall {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("companion-upload-\(UUID().uuidString)", isDirectory: true)
        let copy = folder.appendingPathComponent(source.lastPathComponent)
        do {
            let accessing = source.startAccessingSecurityScopedResource()
            defer { if accessing { source.stopAccessingSecurityScopedResource() } }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: copy)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw CompanionFailure(code: "CLIENT", message: error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: folder) }
        let installed = try await call {
            try await $0.installPluginArchive(.init(
                fileName: source.lastPathComponent, filePath: copy.path, force: force, replace: replace
            ))
        }
        await pluginsChanged()
        return installed
    }

    public func rescanPlugins() async throws -> CompanionPluginRescan {
        let result = try await call { try await $0.rescanPlugins() }
        await pluginsChanged()
        return result
    }

    public func checkPluginUpdates() async throws -> CompanionPluginUpdates {
        let result = try await call { try await $0.pluginUpdates(.init(refresh: true)) }
        await pluginsChanged()
        return result
    }

    public func updateAllPlugins(force: Bool) async throws -> CompanionUpdateAll {
        let result = try await call { try await $0.updateAllPlugins(.init(force: force)) }
        await pluginsChanged()
        return result
    }

    public func pluginVersions(_ id: String, refresh: Bool = false) async throws -> CompanionPluginVersions {
        try await call { try await $0.pluginVersions(.init(id: id, refresh: refresh)) }
    }

    /// Installs `version` from the plugin's repository; nil is the latest.
    public func updatePlugin(_ id: String, version: String?, force: Bool) async throws -> CompanionPluginInstall {
        let installed = try await call { try await $0.updatePlugin(.init(force: force, id: id, version: version)) }
        await pluginsChanged()
        return installed
    }

    public func rollbackPlugin(_ id: String, version: String, force: Bool) async throws -> CompanionPluginInstall {
        let installed = try await call { try await $0.rollbackPlugin(.init(force: force, id: id, version: version)) }
        await pluginsChanged()
        return installed
    }

    /// Turning a plugin off, saving its settings, restarting and removing it
    /// stop its process: while runs download through it the server refuses
    /// with `PLUGIN_BUSY`, and `force` goes ahead and stops those downloads.
    public func setPlugin(_ id: String, enabled: Bool? = nil, pinned: Bool? = nil, force: Bool = false) async throws {
        replace(try await call {
            try await $0.setPlugin(.init(enabled: enabled, force: force, id: id, pinned: pinned))
        })
        await refresh()
    }

    /// `values` maps setting keys to new values; nil clears one.
    public func savePluginSettings(_ id: String, values: [String: Any?], force: Bool = false) async throws {
        replace(try await call {
            try await $0.savePluginSettings(.init(force: force, id: id, valuesJson: CompanionJSON.object(values)))
        })
    }

    public func restartPlugin(_ id: String, force: Bool = false) async throws {
        replace(try await call { try await $0.restartPlugin(.init(force: force, id: id)) })
    }

    /// Runs an action with the values of its fields (nil values become
    /// `null`), or answers the follow-up `step` an earlier result asked for.
    public func runPluginAction(
        _ id: String,
        actionId: String,
        inputs: [String: Any?]? = nil,
        step: String? = nil
    ) async throws -> CompanionActionResult {
        let inputsJson = inputs.map { CompanionJSON.object($0) }
        let result = try await call {
            try await $0.runPluginAction(.init(actionId: actionId, id: id, inputsJson: inputsJson, step: step))
        }
        await loadPlugins()
        return result
    }

    public func removePlugin(_ id: String, force: Bool = false) async throws {
        try await call { try await $0.removePlugin(.init(force: force, id: id)) }
        await pluginsChanged()
    }

    // MARK: Calls

    @discardableResult
    func call<Value: Sendable>(
        _ operation: @escaping @Sendable (CompanionClient) async throws -> Value
    ) async throws -> Value {
        do {
            return try await operation(client())
        } catch {
            throw CompanionFailure(error)
        }
    }

    private func load<Value: Sendable & Equatable>(
        _ keyPath: ReferenceWritableKeyPath<CompanionStore, CompanionLoad<Value>>,
        _ operation: @escaping @Sendable (CompanionClient) async throws -> Value
    ) async {
        let current = generation
        self[keyPath: keyPath].isLoading = true
        do {
            let value = try await call(operation)
            guard current == generation else { return }
            self[keyPath: keyPath].value = value
            self[keyPath: keyPath].failure = nil
        } catch {
            guard current == generation else { return }
            let failure = CompanionFailure(error)
            if !failure.isCancellation { self[keyPath: keyPath].failure = failure }
        }
        self[keyPath: keyPath].isLoading = false
    }
}
