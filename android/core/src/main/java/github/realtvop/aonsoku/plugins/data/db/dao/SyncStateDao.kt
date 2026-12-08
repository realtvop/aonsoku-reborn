package github.realtvop.aonsoku.plugins.data.db.dao

import androidx.room.Dao
import androidx.room.Query
import github.realtvop.aonsoku.plugins.data.db.entity.SyncStateEntity

@Dao
interface SyncStateDao {
    @Query("SELECT * FROM syncState WHERE key = :key") suspend fun get(key: String): SyncStateEntity?
    @Query("DELETE FROM syncState") suspend fun deleteAll()
}
