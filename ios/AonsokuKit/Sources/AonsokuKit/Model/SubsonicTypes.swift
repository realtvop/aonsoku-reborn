import Foundation

/// Errors from Subsonic calls.
public enum SubsonicAPIError: Error, Equatable, Sendable, LocalizedError {
    case notSignedIn
    case offline
    case timedOut
    case cancelled
    case http(status: Int)
    /// Subsonic error 40 or 41: wrong credentials or unsupported token auth.
    case authenticationFailed(message: String)
    /// Subsonic error 50: the user lacks the role for this call.
    case notAuthorized(message: String)
    /// Subsonic error 70.
    case notFound(message: String)
    /// The server does not implement the endpoint (HTTP 404/501, or a
    /// Subsonic error for an unknown method).
    case unsupported
    /// Any other `status: "failed"` response.
    case server(code: Int, message: String)
    /// The body was not a `subsonic-response` envelope or a field had the
    /// wrong shape.
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: "Not signed in"
        case .offline: "The server is unreachable"
        case .timedOut: "The request timed out"
        case .cancelled: "The request was cancelled"
        case let .http(status): "HTTP \(status)"
        case let .authenticationFailed(message),
             let .notAuthorized(message),
             let .notFound(message),
             let .server(_, message),
             let .invalidResponse(message):
            message
        case .unsupported: "The server does not support this request"
        }
    }

    /// True for failures that a cached copy can stand in for.
    public var isConnectivityFailure: Bool {
        switch self {
        case .offline, .timedOut, .http: true
        default: false
        }
    }
}

/// Changes for `updatePlaylist`. Nil fields stay unchanged.
public struct PlaylistChanges: Hashable, Sendable {
    public var name: String?
    public var comment: String?
    public var isPublic: Bool?
    public var songIdsToAdd: [String]
    /// Zero-based positions in the playlist before the update.
    public var songIndexesToRemove: [Int]

    public init(
        name: String? = nil,
        comment: String? = nil,
        isPublic: Bool? = nil,
        songIdsToAdd: [String] = [],
        songIndexesToRemove: [Int] = []
    ) {
        self.name = name
        self.comment = comment
        self.isPublic = isPublic
        self.songIdsToAdd = songIdsToAdd
        self.songIndexesToRemove = songIndexesToRemove
    }

    public var isEmpty: Bool {
        name == nil && comment == nil && isPublic == nil
            && songIdsToAdd.isEmpty && songIndexesToRemove.isEmpty
    }
}

/// Items for `star` and `unstar`.
public struct StarTarget: Hashable, Sendable {
    public var songIds: [String]
    public var albumIds: [String]
    public var artistIds: [String]

    public init(songIds: [String] = [], albumIds: [String] = [], artistIds: [String] = []) {
        self.songIds = songIds
        self.albumIds = albumIds
        self.artistIds = artistIds
    }

    public static func song(_ id: String) -> StarTarget { StarTarget(songIds: [id]) }
    public static func album(_ id: String) -> StarTarget { StarTarget(albumIds: [id]) }
    public static func artist(_ id: String) -> StarTarget { StarTarget(artistIds: [id]) }
}

/// Result counts and offsets for `search3`.
public struct SearchPage: Hashable, Sendable {
    public var artistCount: Int
    public var artistOffset: Int
    public var albumCount: Int
    public var albumOffset: Int
    public var songCount: Int
    public var songOffset: Int

    public init(
        artistCount: Int = 20,
        artistOffset: Int = 0,
        albumCount: Int = 20,
        albumOffset: Int = 0,
        songCount: Int = 20,
        songOffset: Int = 0
    ) {
        self.artistCount = artistCount
        self.artistOffset = artistOffset
        self.albumCount = albumCount
        self.albumOffset = albumOffset
        self.songCount = songCount
        self.songOffset = songOffset
    }

    public static func songs(count: Int, offset: Int) -> SearchPage {
        SearchPage(artistCount: 0, albumCount: 0, songCount: count, songOffset: offset)
    }

    public static func albums(count: Int, offset: Int) -> SearchPage {
        SearchPage(artistCount: 0, albumCount: count, albumOffset: offset, songCount: 0)
    }
}

/// One `structuredLyrics` entry from OpenSubsonic `getLyricsBySongId`.
public struct SubsonicStructuredLyrics: Hashable, Sendable {
    public struct Line: Hashable, Sendable {
        /// Milliseconds; nil for unsynced lyrics.
        public var start: Int?
        public var value: String

        public init(start: Int? = nil, value: String) {
            self.start = start
            self.value = value
        }
    }

    public var lang: String
    public var synced: Bool
    /// Milliseconds to add to every line start.
    public var offset: Int
    public var displayArtist: String?
    public var displayTitle: String?
    public var lines: [Line]

    public init(
        lang: String = "xxx",
        synced: Bool,
        offset: Int = 0,
        displayArtist: String? = nil,
        displayTitle: String? = nil,
        lines: [Line]
    ) {
        self.lang = lang
        self.synced = synced
        self.offset = offset
        self.displayArtist = displayArtist
        self.displayTitle = displayTitle
        self.lines = lines
    }
}
