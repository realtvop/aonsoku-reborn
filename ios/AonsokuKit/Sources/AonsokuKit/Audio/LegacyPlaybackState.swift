import Foundation
import GRDB

/// The queue the pre-core native player persisted (`playbackState`, or the
/// web player's `queueState` it migrated from) or another app left on this
/// device, waiting for the core to import it once. Nothing writes a native
/// queue any more; this only reads, adopts and clears the stored rows.
struct LegacyPlaybackState {
    let db: DatabasePool

    private var repository: PlaybackStateRepository { PlaybackStateRepository(db: db) }

    func load() -> PlaybackPersistState? {
        repository.load() ?? migratedWebQueue()
    }

    func save(_ state: PlaybackPersistState) throws {
        try repository.save(state)
    }

    func clear() throws {
        try db.write { db in
            try db.execute(sql: "DELETE FROM playbackState WHERE key = 'current'")
            try db.execute(sql: "DELETE FROM queueState WHERE key = 'current'")
        }
    }

    private func migratedWebQueue() -> PlaybackPersistState? {
        guard let json = try? db.read({ db in
            try String.fetchOne(db, sql: "SELECT stateJson FROM queueState WHERE key = 'current'")
        }) else {
            return nil
        }
        return PlaybackPersistState(webQueue: Data(json.utf8))
    }
}
