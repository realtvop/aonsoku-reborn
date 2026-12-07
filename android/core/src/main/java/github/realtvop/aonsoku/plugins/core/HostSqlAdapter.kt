package github.realtvop.aonsoku.plugins.core

import android.content.Context
import android.database.Cursor
import android.os.CancellationSignal
import androidx.sqlite.db.SimpleSQLiteQuery
import androidx.sqlite.db.SupportSQLiteDatabase
import androidx.sqlite.db.SupportSQLiteOpenHelper
import androidx.sqlite.db.framework.FrameworkSQLiteOpenHelperFactory
import github.realtvop.aonsoku.sdk.generated.HostErrorKind
import github.realtvop.aonsoku.sdk.generated.HostSqlExecuteError
import github.realtvop.aonsoku.sdk.generated.HostSqlExecuteErrorException
import github.realtvop.aonsoku.sdk.generated.HostSqlQueryError
import github.realtvop.aonsoku.sdk.generated.HostSqlQueryErrorException
import github.realtvop.aonsoku.sdk.generated.HostSqlTransactionError
import github.realtvop.aonsoku.sdk.generated.HostSqlTransactionErrorException
import github.realtvop.aonsoku.sdk.generated.HostSqlTransactionPayload
import github.realtvop.aonsoku.sdk.generated.SqlExecuteResult
import github.realtvop.aonsoku.sdk.generated.SqlQueryResult
import github.realtvop.aonsoku.sdk.generated.SqlStatement
import github.realtvop.aonsoku.sdk.generated.SqlValue
import java.io.Closeable
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.withContext
import okio.ByteString.Companion.decodeBase64
import okio.ByteString.Companion.toByteString

internal class HostSqlAdapter(
    private val database: () -> SupportSQLiteDatabase,
    private val owner: Closeable? = null,
    private val cancellationSignal: () -> CancellationSignal? = ::CancellationSignal,
) : Closeable {
    private val lock = Any()
    private var closed = false

    suspend fun sqlExecute(payload: SqlStatement): SqlExecuteResult = operation(
        { transaction { db -> execute(db, payload) } },
        { HostSqlExecuteErrorException(HostSqlExecuteError.HostError(HostErrorKind.Other)) },
    )

    suspend fun sqlQuery(payload: SqlStatement): SqlQueryResult = withContext(Dispatchers.IO) {
        suspendCancellableCoroutine { continuation ->
            try {
                val signal = cancellationSignal()
                continuation.invokeOnCancellation { signal?.cancel() }
                val result = synchronized(lock) {
                    continuation.context.ensureActive()
                    check(!closed)
                    validate(payload.sql)
                    database().query(SimpleSQLiteQuery(payload.sql, bindings(payload)), signal).use { cursor ->
                        val columns = cursor.columnNames.toList()
                        var budget = replyBudget - columns.sumOf { 3L + 6L * it.length }
                        require(budget >= 0)
                        val rows = buildList {
                            while (true) {
                                continuation.context.ensureActive()
                                if (!cursor.moveToNext()) break
                                add(columns.indices.map { index ->
                                    value(cursor, index).also { cell ->
                                        budget -= 64L + when (cell) {
                                            is SqlValue.Text -> 6L * cell.value.length
                                            is SqlValue.BlobBase64 -> cell.value.length.toLong()
                                            else -> 0L
                                        }
                                        require(budget >= 0)
                                    }
                                })
                            }
                        }
                        SqlQueryResult(columns, rows)
                    }
                }
                continuation.resume(result)
            } catch (error: Exception) {
                continuation.resumeWithException(
                    if (error is CancellationException) error
                    else HostSqlQueryErrorException(HostSqlQueryError.HostError(HostErrorKind.Other)),
                )
            }
        }
    }

    suspend fun sqlTransaction(payload: HostSqlTransactionPayload): List<SqlExecuteResult> = operation(
        {
            payload.statements.forEach { validate(it.sql) }
            transaction { db ->
                val results = payload.statements.map { execute(db, it) }
                if (payload.statements.any {
                        it.sql.startsWith("INSERT OR IGNORE INTO kv_snapshots") &&
                            it.params.firstOrNull() == SqlValue.Text(migrationMarker)
                    } && db.hasTable("main", stagedImport)
                ) {
                    legacyTables.forEach { db.execSQL("DROP TABLE IF EXISTS main.$it") }
                    db.execSQL("DROP TABLE main.$stagedImport")
                }
                results
            }
        },
        { HostSqlTransactionErrorException(HostSqlTransactionError.HostError(HostErrorKind.Other)) },
    )

    /** Copies a known owner's Room metadata before the core's first SQL request. */
    suspend fun stageLegacyLibrary(path: String) = withContext(Dispatchers.IO) {
        synchronized(lock) {
            check(!closed)
            val db = database()
            if (db.hasTable("main", "kv_snapshots") || db.hasTable("main", stagedImport)) return@synchronized
            db.execSQL("ATTACH DATABASE ? AS legacy_library", arrayOf(path))
            try {
                db.transaction {
                    for (table in legacyTables) {
                        if (db.hasTable("legacy_library", table)) {
                            db.execSQL("CREATE TABLE main.$table AS SELECT * FROM legacy_library.$table")
                        }
                    }
                    db.execSQL("CREATE TABLE main.$stagedImport (ready INTEGER)")
                }
            } finally {
                db.execSQL("DETACH DATABASE legacy_library")
            }
        }
    }

    private fun SupportSQLiteDatabase.hasTable(schema: String, name: String): Boolean =
        query(SimpleSQLiteQuery("SELECT 1 FROM $schema.sqlite_master WHERE type = 'table' AND name = ?", arrayOf(name)))
            .use { it.moveToFirst() }

    private suspend fun <T> operation(
        operation: SupportSQLiteDatabase.() -> T,
        failure: () -> Exception,
    ): T = withContext(Dispatchers.IO) {
        val context = currentCoroutineContext()
        synchronized(lock) {
            try {
                context.ensureActive()
                check(!closed)
                database().operation()
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                throw failure()
            }
        }
    }

    private fun <T> SupportSQLiteDatabase.transaction(operation: (SupportSQLiteDatabase) -> T): T {
        beginTransaction()
        try {
            val result = operation(this)
            setTransactionSuccessful()
            return result
        } finally {
            endTransaction()
        }
    }

    private fun execute(db: SupportSQLiteDatabase, payload: SqlStatement): SqlExecuteResult {
        val verb = validate(payload.sql)
        val total = db.longResult("SELECT total_changes()")
        val previousRowId = db.longResult("SELECT last_insert_rowid()")
        val args = bindings(payload)
        val insertId = db.compileStatement(payload.sql).use { statement ->
            SimpleSQLiteQuery.bind(statement, args)
            if (verb == "INSERT" || verb == "REPLACE") statement.executeInsert()
            else { statement.execute(); null }
        }
        val rows = if (db.longResult("SELECT total_changes()") == total) 0L else db.longResult("SELECT changes()")
        val lastRowId = db.longResult("SELECT last_insert_rowid()")
        return SqlExecuteResult(
            lastInsertRowId = lastRowId.takeIf { rows > 0 && (lastRowId != previousRowId || insertId == lastRowId) }?.toString(),
            rowsAffected = rows,
        )
    }

    private fun SupportSQLiteDatabase.longResult(sql: String): Long =
        compileStatement(sql).use { it.simpleQueryForLong() }

    private fun bindings(statement: SqlStatement): Array<Any?> = statement.params.map { param ->
        when (param) {
            SqlValue.Null -> null
            is SqlValue.Int -> param.value.toLong().also { require(it.toString() == param.value) }
            is SqlValue.Real -> param.value.also { require(it.isFinite()) }
            is SqlValue.Text -> param.value
            is SqlValue.BlobBase64 -> checkNotNull(param.value.decodeBase64()).toByteArray()
        }
    }.toTypedArray()

    private fun value(cursor: Cursor, index: Int): SqlValue = when (cursor.getType(index)) {
        Cursor.FIELD_TYPE_NULL -> SqlValue.Null
        Cursor.FIELD_TYPE_INTEGER -> SqlValue.Int(cursor.getLong(index).toString())
        Cursor.FIELD_TYPE_FLOAT -> SqlValue.Real(cursor.getDouble(index).also { require(it.isFinite()) })
        Cursor.FIELD_TYPE_STRING -> SqlValue.Text(cursor.getString(index))
        Cursor.FIELD_TYPE_BLOB -> SqlValue.BlobBase64(cursor.getBlob(index).toByteString().base64())
        else -> error("Unknown SQLite value type")
    }

    fun drain() = synchronized(lock) { Unit }

    override fun close() = synchronized(lock) {
        if (!closed) {
            closed = true
            owner?.close()
        }
    }

    companion object {
        private val legacyTables = listOf("album", "artist", "song", "playlist", "playlistDetail", "genre", "syncState")
        private const val stagedImport = "android_core_legacy_import"
        private const val migrationMarker = "migration.native-library.v1"
        private const val replyBudget = 8L * 1024 * 1024
        private val sqlVerb = Regex("""^(?:[\s;\uFEFF]+|--[^\n]*|/\*.*?\*/)*([A-Za-z]+)""", RegexOption.DOT_MATCHES_ALL)
        private val transactionControl = setOf("BEGIN", "COMMIT", "END", "ROLLBACK", "SAVEPOINT", "RELEASE")

        private fun validate(sql: String): String {
            require('\u0000' !in sql)
            val verb = requireNotNull(sqlVerb.find(sql)).groupValues[1].uppercase()
            require(verb !in transactionControl)
            return verb
        }

        fun production(context: Context): HostSqlAdapter {
            val config = SupportSQLiteOpenHelper.Configuration.builder(context.applicationContext)
                .name(DATABASE_NAME)
                .callback(object : SupportSQLiteOpenHelper.Callback(1) {
                    override fun onConfigure(db: SupportSQLiteDatabase) {
                        db.setForeignKeyConstraintsEnabled(true)
                    }
                    override fun onCreate(db: SupportSQLiteDatabase) = Unit
                    override fun onUpgrade(db: SupportSQLiteDatabase, oldVersion: Int, newVersion: Int) = Unit
                }).build()
            val helper = FrameworkSQLiteOpenHelperFactory().create(config)
            return HostSqlAdapter({ helper.writableDatabase }, helper)
        }

        const val DATABASE_NAME = "unified-core.sqlite"
    }
}
