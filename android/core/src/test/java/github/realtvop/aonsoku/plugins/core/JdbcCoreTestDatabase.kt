package github.realtvop.aonsoku.plugins.core

import android.database.Cursor
import androidx.sqlite.db.SupportSQLiteDatabase
import androidx.sqlite.db.SupportSQLiteProgram
import androidx.sqlite.db.SupportSQLiteQuery
import androidx.sqlite.db.SupportSQLiteStatement
import java.io.Closeable
import java.sql.DriverManager
import java.sql.PreparedStatement
import java.sql.Types
import org.mockito.Mockito.mock

/**
 * Back Android's interfaces with real SQLite on the host JVM. SQLite still
 * prepares every statement, evaluates bound parameters, and owns rollback.
 */
internal class JdbcCoreTestDatabase : Closeable {
    private val connection = DriverManager.getConnection("jdbc:sqlite::memory:")
    private var successful = false

    val database: SupportSQLiteDatabase = mock(SupportSQLiteDatabase::class.java) { invocation ->
        when (invocation.method.name) {
            "beginTransaction" -> {
                successful = false
                connection.autoCommit = false
                null
            }
            "setTransactionSuccessful" -> {
                successful = true
                null
            }
            "endTransaction" -> {
                if (successful) connection.commit() else connection.rollback()
                connection.autoCommit = true
                null
            }
            "compileStatement" -> statement(connection.prepareStatement(invocation.getArgument(0)))
            "query" -> query(invocation.getArgument(0))
            else -> error("Unexpected database call: ${invocation.method.name}")
        }
    }

    private fun query(query: SupportSQLiteQuery): Cursor {
        val statement = connection.prepareStatement(query.sql)
        query.bindTo(mock(SupportSQLiteProgram::class.java) { invocation ->
            bind(statement, invocation.method.name, invocation.arguments)
        })
        val result = statement.executeQuery()
        val columns = Array(result.metaData.columnCount) { result.metaData.getColumnLabel(it + 1) }
        return mock(Cursor::class.java) { invocation ->
            val index = (invocation.arguments.firstOrNull() as? Int ?: -1) + 1
            when (invocation.method.name) {
                "getColumnNames" -> columns
                "moveToNext" -> result.next()
                "getType" -> when (val value = result.getObject(index)) {
                    null -> Cursor.FIELD_TYPE_NULL
                    is Int, is Long -> Cursor.FIELD_TYPE_INTEGER
                    is Double, is Float -> Cursor.FIELD_TYPE_FLOAT
                    is String -> Cursor.FIELD_TYPE_STRING
                    is ByteArray -> Cursor.FIELD_TYPE_BLOB
                    else -> error("Unexpected SQLite value type: ${value::class.simpleName}")
                }
                "getLong" -> result.getLong(index)
                "getDouble" -> result.getDouble(index)
                "getString" -> result.getString(index)
                "getBlob" -> result.getBytes(index)
                "close" -> { statement.close(); null }
                else -> error("Unexpected cursor call: ${invocation.method.name}")
            }
        }
    }

    private fun statement(statement: PreparedStatement): SupportSQLiteStatement =
        mock(SupportSQLiteStatement::class.java) { invocation ->
            when (invocation.method.name) {
                "execute" -> { statement.execute(); null }
                "executeInsert" -> {
                    if (statement.executeUpdate() == 0) -1L
                    else connection.createStatement().use { query ->
                        query.executeQuery("SELECT last_insert_rowid()").use { it.next(); it.getLong(1) }
                    }
                }
                "simpleQueryForLong" -> statement.executeQuery().use { it.next(); it.getLong(1) }
                "close" -> { statement.close(); null }
                else -> bind(statement, invocation.method.name, invocation.arguments)
            }
        }

    private fun bind(statement: PreparedStatement, name: String, args: Array<Any>): Any? {
        val index = args[0] as Int
        when (name) {
            "bindNull" -> statement.setNull(index, Types.NULL)
            "bindLong" -> statement.setLong(index, args[1] as Long)
            "bindDouble" -> statement.setDouble(index, args[1] as Double)
            "bindString" -> statement.setString(index, args[1] as String)
            "bindBlob" -> statement.setBytes(index, args[1] as ByteArray)
            else -> error("Unexpected bind call: $name")
        }
        return null
    }

    override fun close() = connection.close()
}
