import Foundation
import GRDB

public final class LibraryService: @unchecked Sendable {
    private let dbManager: DatabaseManager
    var databasePath: String { dbManager.dbPool.path }
    private let imageCache: ImageCacheManager

    init(dbManager: DatabaseManager = .shared, storage: StorageLayout = .current) {
        self.dbManager = dbManager
        imageCache = ImageCacheManager(db: dbManager.dbPool, storage: storage)
    }

    /// Whether the native library holds a completed sync, so the core can
    /// import it once.
    @discardableResult
    public func initialize() -> LibraryInitialization {
        let hasData = (try? SyncStateRepository(
            db: dbManager.dbPool
        ).getFullSyncTimestamp()) != nil
        return LibraryInitialization(ready: true, needsMigration: !hasData)
    }

    public func lyrics(songId: String) throws -> LibraryLyrics? {
        let repository = LyricsRepository(db: dbManager.dbPool)
        let result = try repository.getBySongId(songId)
        if result != nil { try? repository.updateAccessTime(songId: songId) }
        return result?.libraryValue
    }

    func updateLyrics(
        songId: String, _ update: @escaping (LibraryLyrics?) throws -> (content: String, synced: Bool)?
    ) throws {
        try dbManager.dbPool.write { db in
            let previous = try LyricsRecord.fetchOne(db, key: songId)
            guard let updated = try update(previous?.libraryValue) else {
                _ = try previous?.delete(db)
                return
            }
            let now = Int(Date().timeIntervalSince1970 * 1000)
            try LyricsRecord(
                songId: songId, content: updated.content, synced: updated.synced,
                cachedAt: now, lastAccessedAt: now
            ).save(db, onConflict: .replace)
        }
    }

    func storeImportedLyrics(
        songId: String,
        content: String,
        synced: Bool,
        cachedAt: Int,
        lastAccessedAt: Int
    ) throws {
        try LyricsRepository(db: dbManager.dbPool).upsert(LyricsRecord(
            songId: songId,
            content: content,
            synced: synced,
            cachedAt: cachedAt,
            lastAccessedAt: lastAccessedAt
        ))
    }

    // Cache-index access stays internal so UI code cannot bypass
    // DownloadsStore's source, quota and file-lifetime rules.
    func cacheMetadata() throws -> [CacheMetaRecord] {
        try CacheMetaRepository(db: dbManager.dbPool).getAll()
    }

    func upsertCacheMetadata(_ record: CacheMetaRecord) throws {
        try CacheMetaRepository(db: dbManager.dbPool).upsert(record)
    }

    func upsertCacheMetadata(_ records: [CacheMetaRecord]) throws {
        try CacheMetaRepository(db: dbManager.dbPool).bulkUpsert(records)
    }

    func deleteCacheMetadata(keys: [String]) throws {
        try CacheMetaRepository(db: dbManager.dbPool).delete(keys: keys)
    }

    /// For components that write many index rows on a background queue, such
    /// as the desktop downloads import.
    func cacheMetaRepository() -> CacheMetaRepository {
        CacheMetaRepository(db: dbManager.dbPool)
    }

    public func availability() -> LibraryAvailability {
        let timestamp = try? SyncStateRepository(
            db: dbManager.dbPool
        ).getFullSyncTimestamp()
        return LibraryAvailability(
            available: timestamp != nil,
            lastSyncedAt: timestamp
        )
    }

    public func storeCover(
        id: String,
        data: Data,
        contentType: String,
        size: String
    ) throws -> LibraryCachedImage {
        let url = try imageCache.storeCoverImage(
            coverArtId: id,
            data: data,
            contentType: contentType,
            coverSize: size
        )
        return cachedImage(
            id: id,
            url: url,
            contentType: contentType,
            requestedSize: size
        )
    }

    public func resolveCover(id: String, requestedSize: String) -> LibraryCachedImage? {
        imageCache.resolveCoverImage(coverArtId: id).map {
            cachedImage(id: id, url: $0, contentType: nil, requestedSize: requestedSize)
        }
    }

    public func coverSize(id: String) -> LibraryCoverSize? {
        imageCache.getCoverImageSize(coverArtId: id).map {
            LibraryCoverSize(sizeBytes: $0.sizeBytes, coverSize: $0.coverSize)
        }
    }

    public func deleteCover(id: String) throws -> Bool {
        try imageCache.deleteCoverImage(coverArtId: id)
    }

    public func clearCovers() throws -> Int {
        try imageCache.clearCoverImages()
    }

    /// Removes server-owned metadata and cached artwork before a different
    /// Subsonic account is allowed to use this process-wide service graph.
    func resetAccountData(clearCachedFiles: Bool = true) throws {
        if clearCachedFiles { _ = try imageCache.clearCoverImages() }
        try dbManager.dbPool.write { db in
            _ = try ArtistRecord.deleteAll(db)
            _ = try AlbumRecord.deleteAll(db)
            _ = try SongRecord.deleteAll(db)
            _ = try PlaylistRecord.deleteAll(db)
            _ = try PlaylistDetailRecord.deleteAll(db)
            _ = try GenreRecord.deleteAll(db)
            _ = try LyricsRecord.deleteAll(db)
            _ = try CacheMetaRecord.deleteAll(db)
            _ = try SyncStateRecord.deleteAll(db)
            try db.execute(sql: "DELETE FROM queueState")
            try db.execute(sql: "DELETE FROM playbackState")
            try db.execute(sql: "DELETE FROM playHistory")
        }
    }

    public func downloadCover(id: String, size: String) async throws -> LibraryCachedImage {
        let url = try await imageCache.downloadCoverImage(coverArtId: id, size: size)
        return cachedImage(id: id, url: url, contentType: nil, requestedSize: size)
    }

    public func downloadAvatar(username: String, size: String) async throws -> LibraryCachedImage {
        let url = try await imageCache.downloadAvatar(username: username, size: size)
        return cachedImage(id: username, url: url, contentType: nil, requestedSize: size)
    }

    private func cachedImage(
        id: String,
        url: URL,
        contentType: String?,
        requestedSize: String
    ) -> LibraryCachedImage {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return LibraryCachedImage(
            id: id,
            uri: url.absoluteString,
            contentType: contentType,
            sizeBytes: (attributes?[.size] as? NSNumber)?.intValue,
            requestedSize: requestedSize
        )
    }
}

private extension LyricsRecord {
    var libraryValue: LibraryLyrics {
        LibraryLyrics(
            songId: songId,
            content: content,
            synced: synced,
            cachedAt: cachedAt,
            lastAccessedAt: lastAccessedAt
        )
    }
}
