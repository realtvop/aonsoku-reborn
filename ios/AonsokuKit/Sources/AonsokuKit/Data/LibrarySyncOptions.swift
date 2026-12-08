import Foundation

/// Options for a library sync started by the app.
public struct LibrarySyncOptions: Hashable, Sendable {
    /// Cover art downloaded after the metadata tiers (web sync `coverArt`
    /// phase).
    public struct CoverArt: Hashable, Sendable {
        /// Parallel downloads, 1...8.
        public var concurrency: Int
        /// Songs use their album's cover, so song covers are skipped and
        /// every album id is cached too.
        public var useAlbumCoverForSongs: Bool
        /// Albums whose songs keep their own covers; with
        /// `useAlbumCoverForSongs` their songs' covers are cached as well.
        public var trackCoverAlbumIds: Set<String>
        /// Requested pixel size.
        public var size: String

        public init(
            concurrency: Int = 4, useAlbumCoverForSongs: Bool = false,
            trackCoverAlbumIds: Set<String> = [], size: String = "700"
        ) {
            self.concurrency = concurrency
            self.useAlbumCoverForSongs = useAlbumCoverForSongs
            self.trackCoverAlbumIds = trackCoverAlbumIds
            self.size = size
        }
    }

    /// nil skips the cover art phase.
    public var coverArt: CoverArt?

    public init(coverArt: CoverArt? = nil) {
        self.coverArt = coverArt
    }
}
