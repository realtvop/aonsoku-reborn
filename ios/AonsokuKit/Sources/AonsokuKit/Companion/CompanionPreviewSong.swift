import AonsokuCoreGenerated
import Foundation

/// Companion previews (Discovery search results, staged run artifacts and
/// library files) play as ordinary queue songs through the core's Queue and
/// Playback RPCs. Such a song is told apart by its ID alone, like the core's
/// `@aonsoku/core/companion-shared` (`preview-song.ts`), which this mirrors:
///
/// - song ID: `companion-preview:<media path>`, e.g.
///   `companion-preview:/v1/discovery/preview?provider=yt-dlp&externalId=abc`;
/// - cover art ID: `companion-preview:<artwork path or provider URL>`, or none;
/// - album and artist IDs: `companion-preview:<item path>`, e.g.
///   `companion-preview:/v1/discovery/items/example/album/abc`, where the
///   source has a page for them, or none. The router opens that page; such an
///   ID is never a cover and never reaches the library or the server.
///
/// Neither ever holds the Companion address or token: the core adds them when
/// it hands the player a URL, and `CompanionStore` when it loads artwork.
/// Previews stay on this device: they are never scrobbled, downloaded or
/// handed off, and the device publishes no coordination snapshot while its
/// queue holds one. A source's song (`item(of:)`) stays in the device's own
/// play history; a run's file and one of the music folder do not.
public enum CompanionPreviewSong {
    public static let idPrefix = "companion-preview:"

    /// Whether a song or cover art ID belongs to a Companion preview.
    public static func isPreviewId(_ id: String?) -> Bool {
        guard let id else { return false }
        return id.hasPrefix(idPrefix) && id.count > idPrefix.count
    }

    /// The song ID of a preview of `mediaPath` (a path the server returned).
    public static func songId(mediaPath: String) -> String {
        idPrefix + mediaPath
    }

    /// The cover art ID of a preview's artwork; nil when it has none.
    public static func coverArtId(artworkPath: String?) -> String? {
        guard let artworkPath, !artworkPath.isEmpty else { return nil }
        return idPrefix + artworkPath
    }

    /// The media path in a preview song ID, or the artwork path or provider
    /// URL in a preview cover art ID; nil for any other ID.
    public static func path(of id: String?) -> String? {
        guard let id, isPreviewId(id) else { return nil }
        return String(id.dropFirst(idPrefix.count))
    }

    /// The source (provider ID) a preview song came from, read from its
    /// media path; nil for a file of the music folder and any other ID.
    public static func provider(of id: String?) -> String? {
        guard let path = path(of: id),
              let query = path.split(separator: "#").first?.split(separator: "?").dropFirst().first,
              let pair = query.split(separator: "&").first(where: { $0.hasPrefix("provider=") }) else { return nil }
        let value = String(pair.dropFirst("provider=".count))
        return value.range(of: "^[a-z0-9][a-z0-9-]{0,63}$", options: .regularExpression) == nil ? nil : value
    }

    /// The source's item a Discovery preview plays, read from its media path;
    /// nil for a run's file, a file of the music folder and any other song.
    public static func item(of id: String?) -> (provider: String, externalId: String)? {
        guard let path = path(of: id), path.hasPrefix("/v1/discovery/preview?"),
              let query = path.split(separator: "#").first?.split(separator: "?", maxSplits: 1).last else { return nil }
        func value(_ name: String) -> String? {
            query.split(separator: "&").first { $0.hasPrefix("\(name)=") }.flatMap {
                $0.dropFirst(name.count + 1).replacingOccurrences(of: "+", with: " ").removingPercentEncoding
            }
        }
        guard let provider = value("provider"), let externalId = value("externalId"),
              !provider.isEmpty, !externalId.isEmpty else { return nil }
        return (provider, externalId)
    }

    /// The web page of the item a Discovery preview plays, read from its media
    /// path; nil when the source gave none.
    public static func webPage(of id: String?) -> URL? {
        guard let query = path(of: id)?.split(separator: "?", maxSplits: 1).dropFirst().first,
              let pair = query.split(separator: "&").first(where: { $0.hasPrefix("page=") }),
              let page = pair.dropFirst("page=".count).replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
              let url = URL(string: page), ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }

    /// The album or artist ID of a preview song, which leads to the source's
    /// own page; nil when the source names none.
    public static func itemId(provider: String, kind: CompanionLookupKind, externalId: String?) -> String? {
        guard let externalId, !externalId.isEmpty,
              let provider = provider.addingPercentEncoding(withAllowedCharacters: unreserved),
              let item = externalId.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        return "\(idPrefix)/v1/discovery/items/\(provider)/\(kind.rawValue)/\(item)"
    }

    /// The source's page an album or artist ID leads to; nil for a library ID.
    public static func itemPage(
        of id: String?
    ) -> (provider: String, kind: CompanionLookupKind, externalId: String)? {
        let prefix = "/v1/discovery/items/"
        guard let path = path(of: id), path.hasPrefix(prefix) else { return nil }
        let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 3, let kind = CompanionLookupKind(rawValue: String(parts[1])),
              let provider = String(parts[0]).removingPercentEncoding, !provider.isEmpty,
              let externalId = String(parts[2]).removingPercentEncoding, !externalId.isEmpty else { return nil }
        return (provider, kind, externalId)
    }

    /// What `encodeURIComponent` leaves as it is.
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()"
    )

    /// The cover art ID of a source's icon, loaded like a preview's cover.
    /// Without one the server answers 404 and the badge shows the Discovery
    /// symbol.
    public static func providerIconId(_ provider: String) -> String {
        "\(idPrefix)/v1/discovery/providers/\(provider)/icon"
    }

    /// A preview as a song the player can queue. `duration` is in seconds;
    /// nil or unknown leaves it at 0, and the player then shows the length
    /// the stream reports.
    public static func song(
        mediaPath: String,
        title: String,
        artist: String? = nil,
        artistId: String? = nil,
        album: String? = nil,
        albumId: String? = nil,
        duration: Double? = nil,
        artworkPath: String? = nil
    ) -> Song {
        Song(
            id: songId(mediaPath: mediaPath),
            title: title,
            album: album ?? "",
            albumId: albumId,
            artist: artist ?? "",
            artistId: artistId,
            coverArt: coverArtId(artworkPath: artworkPath),
            duration: duration.flatMap { $0.isFinite && $0 > 0 ? Int($0.rounded()) : nil } ?? 0
        )
    }
}

public extension Song {
    /// A Companion preview rather than a song of the library: it has no
    /// favorite or download, its album and artist are the source's
    /// (`CompanionPreviewSong.itemPage`), and it stays on this device.
    var isCompanionPreview: Bool { CompanionPreviewSong.isPreviewId(id) }
}

/// Artwork bytes for a preview cover ID, for the surfaces that know only the
/// ID (the player's covers, Now Playing, the widget). `AppModel` registers
/// `CompanionStore.artworkData(_:)`, which builds the URL with the device's
/// own connection and keeps the bytes in memory; nothing here is written to
/// the cover cache or reaches the Subsonic server.
public final class CompanionPreviewArtwork: @unchecked Sendable {
    public static let shared = CompanionPreviewArtwork()

    private let lock = NSLock()
    private var loader: (@Sendable (String) async -> Data?)?

    init() {}

    func register(_ loader: @escaping @Sendable (String) async -> Data?) {
        lock.withLock { self.loader = loader }
    }

    /// The artwork of a preview cover ID; nil for any other ID, without a
    /// Companion connection, or when the server has none.
    public func data(for coverArtId: String) async -> Data? {
        guard let path = CompanionPreviewSong.path(of: coverArtId) else { return nil }
        let loader = lock.withLock { self.loader }
        return await loader?(path)
    }
}
