package github.realtvop.aonsoku.plugins.data.db.dao

import androidx.room.Dao
import androidx.room.Query

/**
 * What the pre-core Android library kept in this table. The core owns the
 * library now; the table stays for the schema, the one-time import and
 * erasure.
 */
@Dao
interface PlaylistDao {
    @Query("DELETE FROM playlist") suspend fun deleteAll()
    @Query("DELETE FROM playlistDetail") suspend fun deleteAllDetails()
}
