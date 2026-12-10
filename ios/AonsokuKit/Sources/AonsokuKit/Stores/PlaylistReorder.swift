import AonsokuCoreGenerated
import Foundation

/// The server's playlist no longer holds the songs a new order was made
/// from, so nothing was saved.
public struct PlaylistOrderChangedError: Error, Sendable {
    public init() {}
}

extension LibraryRepository {
    /// The playlist as the server has it now, which replaces the local copy.
    public func serverPlaylist(id: String) async throws -> PlaylistDetail {
        guard id != Playlist.favoritesID else { throw SubsonicAPIError.unsupported }
        return try await coreRequest {
            try await coreLibrary().refreshPlaylist(.init(id: id)).mediaValue
        }
    }

    /// Saves `songIds` as the playlist's order with one request (Subsonic has
    /// no move). The core reads the server's playlist first: unless `songIds`
    /// holds exactly its songs, nothing is written, the local copy is
    /// refreshed and `PlaylistOrderChangedError` is thrown. An unchanged order
    /// sends nothing.
    public func reorderPlaylist(id: String, songIds: [String]) async throws {
        guard id != Playlist.favoritesID else { throw SubsonicAPIError.unsupported }
        do {
            try await coreLibrary().reorderPlaylist(.init(id: id, songIds: songIds))
        } catch LibraryReorderPlaylistError.libraryError(kind: .playlistChanged) {
            throw PlaylistOrderChangedError()
        } catch {
            throw coreStoreError(error)
        }
    }
}
