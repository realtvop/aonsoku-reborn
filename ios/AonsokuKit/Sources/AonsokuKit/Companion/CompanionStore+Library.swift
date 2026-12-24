import AonsokuCoreGenerated
import Foundation

public typealias CompanionAcquisition = CompanionAcquireSuccess
public typealias CompanionAcquisitionState = CompanionAcquireSuccessState

/// A source's song, album or playlist, as far as adding it to the library
/// needs to know it.
public struct CompanionAddItem: Hashable, Sendable {
    public let provider: String
    public let externalId: String
    public let type: CompanionDiscoveryType
    public let title: String
    public let artist: String?
    public let album: String?
    public let durationSec: Double?
    /// The library has it, as far as the server knew when it answered.
    public let isInLibrary: Bool

    /// Nil for an artist or a station, which cannot be added.
    public init?(_ result: CompanionDiscoveryResult) {
        guard let type = CompanionDiscoveryType(rawValue: result.type.rawValue) else { return nil }
        provider = result.provider
        externalId = result.externalId
        self.type = type
        title = result.title
        artist = result.artist
        album = result.album
        durationSec = result.durationSec
        isInLibrary = result.inLibrary || result.librarySongId?.isEmpty == false
    }

    /// The song a preview plays; nil for a run's file, a file of the music
    /// folder and any other song.
    public init?(preview song: Song) {
        guard let item = CompanionPreviewSong.item(of: song.id) else { return nil }
        provider = item.provider
        externalId = item.externalId
        type = .track
        title = song.title
        artist = song.artist.isEmpty ? nil : song.artist
        album = song.album.isEmpty ? nil : song.album
        durationSec = song.duration > 0 ? Double(song.duration) : nil
        isInLibrary = false
    }

    func matches(_ acquisition: CompanionAcquisition) -> Bool {
        acquisition.provider == provider && acquisition.externalId == externalId && acquisition.type == type
    }

    fileprivate var key: String { "\(provider)\n\(type.rawValue)\n\(externalId)" }
}

/// What an Add to Library button shows (`companionAddState` in
/// `packages/core/src/companion/acquisition.ts`).
public enum CompanionAddState: Equatable, Sendable {
    case add
    /// From 0 to 1; nil before the download started.
    case working(progress: Double?)
    case ready
    /// The run that needs the user.
    case attention(runId: String?)
    case failed(message: String)
}

public extension CompanionAcquisitionState {
    /// It changes without anyone acting.
    var isActive: Bool {
        switch self {
        case .queued, .downloading, .importing, .indexing: true
        case .cancelled, .failed, .needsAttention, .ready: false
        }
    }
}

extension CompanionAcquisition {
    /// Songs of a finished one that are still to be found in the library.
    var titlesLeft: Int { state == .ready ? pendingTitles?.count ?? 0 : 0 }
}

/// Whether a library song can be the one a source names. This device's
/// Navidrome may be another than the Companion Server's, where the ID could
/// name any song. A source often adds words to a title, so one title only
/// has to hold the other (`isSameTitle` in the core's `acquisition.ts`).
func isSameCompanionTitle(_ source: String, _ library: String) -> Bool {
    func plain(_ title: String) -> String {
        String(String.UnicodeScalarView(
            title.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars.filter {
                switch $0.properties.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                     .decimalNumber, .letterNumber, .otherNumber: true
                default: false
                }
            }
        ))
    }
    let a = plain(source)
    let b = plain(library)
    guard !a.isEmpty, !b.isEmpty else {
        return source.trimmingCharacters(in: .whitespacesAndNewlines)
            == library.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return a.contains(b) || b.contains(a)
}

// MARK: - Songs the library has

extension CompanionStore {
    /// The library's own copy of a source's song, once it was looked up.
    public func librarySong(for result: CompanionDiscoveryResult) -> Song? {
        guard result.type == .track, let id = librarySongId(of: result) else { return nil }
        return librarySongs[id]
    }

    /// The library's own copy of what a preview plays, once it was added.
    public func librarySong(for item: CompanionAddItem) -> Song? {
        guard item.type == .track, let acquisition = acquisition(for: item), acquisition.state == .ready,
              let id = acquisition.librarySongIds.first else { return nil }
        return librarySongs[id]
    }

    /// The library's own copies of the previews among `songs` that were added,
    /// by the previews' IDs. Looks up the ones it does not know yet.
    func libraryCopies(of songs: [Song]) -> [String: Song] {
        var copies: [String: Song] = [:]
        var unknown: [String: String] = [:]
        for song in songs {
            guard let item = CompanionAddItem(preview: song), let acquisition = acquisition(for: item),
                  acquisition.state == .ready, let id = acquisition.librarySongIds.first else { continue }
            if let copy = librarySongs[id] {
                copies[song.id] = copy
            } else {
                unknown[id] = acquisition.title
            }
        }
        // The list is read every two seconds while something is on its way.
        if unknown != copiesAskedFor {
            copiesAskedFor = unknown
            findLibrarySongs(titles: unknown.map { ($0.key, $0.value) })
        }
        return copies
    }

    private func librarySongId(of result: CompanionDiscoveryResult) -> String? {
        if let id = result.librarySongId, !id.isEmpty { return id }
        // It arrived after the page did.
        guard let item = CompanionAddItem(result), let acquisition = acquisition(for: item),
              acquisition.state == .ready else { return nil }
        return acquisition.librarySongIds.first
    }

    /// Looks up the library's copies of the songs in an answer, so that
    /// they play their own files.
    func findLibrarySongs(_ results: [CompanionDiscoveryResult]) {
        findLibrarySongs(titles: results.compactMap { result in
            guard result.type == .track, let id = librarySongId(of: result) else { return nil }
            return (id, result.title)
        })
    }

    fileprivate func findLibrarySongs(titles: [(id: String, title: String)]) {
        guard let loadLibrarySongs else { return }
        let wanted = Dictionary(titles.filter { librarySongs[$0.id] == nil }, uniquingKeysWith: { first, _ in first })
        guard !wanted.isEmpty else { return }
        let current = generation
        Task { [weak self] in
            // Not there, or no answer: the source's copy plays.
            guard let songs = try? await loadLibrarySongs(Array(wanted.keys)) else { return }
            guard let self, current == generation else { return }
            let found = songs.filter { song in
                wanted[song.id].map { isSameCompanionTitle($0, song.title) } ?? false
            }
            guard !found.isEmpty else { return }
            librarySongs.merge(found.map { ($0.id, $0) }) { _, latest in latest }
        }
    }
}

// MARK: - Add to library

extension CompanionStore {
    /// Whether the server can add to the library; older ones cannot.
    public var canAddToLibrary: Bool {
        guard isConnected, let capabilities else { return false }
        return capabilities.auth.authenticated != false && capabilities.modules.acquisition?.enabled == true
    }

    public func acquisition(for item: CompanionAddItem) -> CompanionAcquisition? {
        acquisitions.first(where: item.matches)
    }

    public func addState(of item: CompanionAddItem) -> CompanionAddState {
        // The ring shows from the press on, not from the server's answer.
        if addsUnderWay.contains(item.key) { return .working(progress: nil) }
        let acquisition = acquisition(for: item)
        if let acquisition, acquisition.state.isActive {
            return .working(progress: acquisition.progress.map { $0 / 100 })
        }
        if let acquisition, acquisition.state == .needsAttention {
            return .attention(runId: acquisition.runId)
        }
        if item.isInLibrary || acquisition?.state == .ready { return .ready }
        if let acquisition, acquisition.state == .failed {
            return .failed(message: acquisition.error?.message ?? "")
        }
        return .add
    }

    /// Adds an item to the library, or tries a failed one again.
    public func addToLibrary(_ item: CompanionAddItem) async throws {
        let failed = acquisition(for: item).flatMap { $0.state == .failed ? $0.id : nil }
        let acquisition = try await send(item) {
            if let failed { return try await $0.retryAcquisition(.init(id: failed)) }
            return try await $0.acquire(.init(
                album: item.album, artist: item.artist, durationSec: item.durationSec,
                externalId: item.externalId, provider: item.provider, title: item.title, type: item.type
            ))
        }
        if let acquisition { addsStartedHere.insert(acquisition.id) }
    }

    public func stopAdding(_ item: CompanionAddItem) async throws {
        guard let id = acquisition(for: item)?.id else { return }
        addsStartedHere.remove(id)
        try await send(item) { try await $0.cancelAcquisition(.init(id: id)) }
    }

    /// Sends a request and puts its answer straight into the list.
    @discardableResult
    private func send(
        _ item: CompanionAddItem,
        _ operation: @escaping @Sendable (CompanionClient) async throws -> CompanionAcquisition
    ) async throws -> CompanionAcquisition? {
        guard addsUnderWay.insert(item.key).inserted else { return nil }
        defer { addsUnderWay.remove(item.key) }
        let current = generation
        let acquisition = try await call(operation)
        guard current == generation else { return nil }
        // A poll that started earlier must not bring the old state back.
        acquisitionEdits += 1
        show([acquisition] + acquisitions.filter { $0.id != acquisition.id })
        return acquisition
    }

    /// What is being added and was added lately, read once per connection
    /// and then every two seconds while something is on its way.
    func loadAcquisitions() async {
        guard canAddToLibrary else { return }
        let current = generation
        let edits = acquisitionEdits
        let list = try? await call { try await $0.acquisitions() }
        guard current == generation else { return }
        if let list, edits == acquisitionEdits { show(list.acquisitions) }
        followAcquisitions()
    }

    private func followAcquisitions() {
        guard acquisitionPoll == nil, acquisitions.contains(where: \.state.isActive) else { return }
        acquisitionPoll = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            acquisitionPoll = nil
            await loadAcquisitions()
        }
    }

    /// A server without a Navidrome account leaves finding the songs it added
    /// to the clients: the core looks with this device's sign-in, now and
    /// every few minutes until all are there.
    private func findAddedSongs() {
        let pending = Dictionary(
            acquisitions.filter { $0.titlesLeft > 0 }.map { ($0.id, $0.titlesLeft) }, uniquingKeysWith: { first, _ in first }
        )
        guard pending != addedSongsSearch?.pending ?? [:] else { return }
        addedSongsSearch?.task.cancel()
        addedSongsSearch = nil
        guard !pending.isEmpty else { return }
        let current = generation
        addedSongsSearch = (pending, Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let list = try? await call { try await $0.findAddedSongs() }
                guard !Task.isCancelled, current == generation else { return }
                if let list {
                    acquisitionEdits += 1
                    show(list.acquisitions)
                }
                try? await Task.sleep(for: .seconds(5 * 60))
            }
        })
    }

    private func show(_ list: [CompanionAcquisition]) {
        let known = knownAcquisitions
        acquisitions = list
        knownAcquisitions = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        defer {
            followAcquisitions()
            findAddedSongs()
        }
        // The first list of a connection is where it starts from.
        guard let known else { return }
        var arrived: [CompanionAcquisition] = []
        for item in list {
            let last = known[item.id]
            // One that was never seen working had nothing to wait for, and
            // one with songs to be found arrives with each that is.
            if item.state == .ready, let last,
               last.state == .ready ? item.titlesLeft < last.titlesLeft : item.titlesLeft == 0 {
                arrived.append(item)
            }
            guard last?.state != item.state, !item.state.isActive, addsStartedHere.contains(item.id) else { continue }
            if item.state == .needsAttention {
                toasts.show(.key("companion.add.needsAttention", ["title": item.title]), duration: .seconds(4))
            } else if item.state == .failed {
                toasts.show(
                    .key("companion.add.failed", ["title": item.title, "message": item.error?.message ?? ""]),
                    style: .error, duration: .seconds(4)
                )
            }
        }
        guard !arrived.isEmpty else { return }
        findLibrarySongs(titles: arrived.compactMap { item in
            guard item.type == .track, let id = item.librarySongIds.first else { return nil }
            return (id, item.title)
        })
        expireExplore()
        libraryArrivals += 1
        libraryArrived?()
    }
}
