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
        /// Requested pixel size.
        public var size: String

        public init(concurrency: Int = 4, useAlbumCoverForSongs: Bool = false, size: String = "700") {
            self.concurrency = concurrency
            self.useAlbumCoverForSongs = useAlbumCoverForSongs
            self.size = size
        }
    }

    /// nil skips the cover art phase.
    public var coverArt: CoverArt?

    public init(coverArt: CoverArt? = nil) {
        self.coverArt = coverArt
    }
}
