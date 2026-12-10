import AonsokuCoreGenerated
import Foundation

extension LibraryRepository {
    /// Saves `songIds` as the playlist's order with one request (Subsonic has
    /// no move). The core reads the server's playlist first: unless `songIds`
    /// holds exactly its songs, nothing is written, the local copy is
    /// refreshed and `PlaylistChangedError` is thrown. An unchanged order
    /// sends nothing.
    public func reorderPlaylist(id: String, songIds: [String]) async throws {
        guard id != Playlist.favoritesID else { throw SubsonicAPIError.unsupported }
        do {
            try await coreLibrary().reorderPlaylist(.init(id: id, songIds: songIds))
        } catch LibraryReorderPlaylistError.libraryError(kind: .playlistChanged) {
            throw PlaylistChangedError()
        } catch {
            throw coreStoreError(error)
        }
    }
}
