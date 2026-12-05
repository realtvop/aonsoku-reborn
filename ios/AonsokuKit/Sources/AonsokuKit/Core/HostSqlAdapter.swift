import AonsokuCoreGenerated
import Foundation
import GRDB
import SQLite3

public struct HostSqlAdapter: Sendable {
    private let writer: any DatabaseWriter

    public init(writer: any DatabaseWriter) { self.writer = writer }

    private static let legacyTables = ["album", "artist", "song", "playlist", "playlistDetail", "genre", "syncState", "preferences"]
    private static let stagedImport = "apple_core_legacy_import"
    private static let migrationMarker = "migration.native-library.v1"

    /// Stages the native library in the core database before its first
    /// account is restored. The core imports these tables on its first SQL
    /// operation and the migration transaction drops the staged copies.
    func stageLegacyLibrary(at path: String) async throws {
        guard writer.path != path else { return }
        try await writer.writeWithoutTransaction { db in
            guard try !db.tableExists("kv_snapshots"), try !db.tableExists(Self.stagedImport) else { return }
            try db.execute(sql: "ATTACH DATABASE ? AS legacy_library", arguments: [path])
            defer { try? db.execute(sql: "DETACH DATABASE legacy_library") }
            try db.inTransaction {
                for table in Self.legacyTables where try db.tableExists(table, in: "legacy_library") {
                    if table == "preferences" {
                        try db.execute(sql: """
                            CREATE TABLE main.preferences AS
                            SELECT key, value, updatedAt FROM legacy_library.preferences WHERE key = 'home.snapshot.v1'
                            """)
                    } else {
                        try db.execute(sql: "CREATE TABLE main.\(table) AS SELECT * FROM legacy_library.\(table)")
                    }
                }
                try db.execute(sql: "CREATE TABLE \(Self.stagedImport) (ready INTEGER)")
                return .commit
            }
        }
    }

    public func sqlExecute(_ payload: SqlStatement) async throws -> SqlExecuteResult {
        do { return try await writer.write { try Self.execute(payload, in: $0) } }
        catch { throw HostSqlExecuteError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func sqlQuery(_ payload: SqlStatement) async throws -> SqlQueryResult {
        do {
            let usesPool = writer is DatabasePool
            return try await writer.read { db in
                // Step a schema-dependent statement so SQLite refreshes the reader's schema
                // before preparing a query that may reference a newly added table or column.
                if usesPool {
                    try db.cachedStatement(sql: "SELECT name FROM main.sqlite_master LIMIT 1").execute()
                }
                let statement = try Self.prepare(payload, in: db)
                guard statement.isReadonly else { throw CoreHostFailure(.other) }
                let rows = try Row.fetchCursor(statement)
                var result: [[SqlValue]] = []
                var budget = Self.replyBudget
                try Self.consume(statement.columnNames.reduce(0) { $0 + 3 + 6 * $1.utf8.count }, from: &budget)
                while try rows.next() != nil {
                    try Self.consume(2, from: &budget)
                    result.append(try (0..<CInt(statement.columnCount)).map {
                        try Self.value(statement.sqliteStatement, column: $0, budget: &budget)
                    })
                }
                return SqlQueryResult(columns: statement.columnNames, rows: result)
            }
        } catch {
            throw HostSqlQueryError.hostError(kind: CoreHostFailure.kind(for: error))
        }
    }

    public func sqlTransaction(_ payload: HostSqlTransactionPayload) async throws -> [SqlExecuteResult] {
        do {
            return try await writer.write { db in
                try payload.statements.forEach { try Self.validate($0.sql) }
                let result = try payload.statements.map { try Self.execute($0, in: db) }
                if payload.statements.contains(where: {
                    $0.sql.hasPrefix("INSERT OR IGNORE INTO kv_snapshots")
                        && $0.params.first == .text(value: Self.migrationMarker)
                }), try db.tableExists(Self.stagedImport) {
                    for table in Self.legacyTables {
                        try db.execute(sql: "DROP TABLE IF EXISTS \(table)")
                    }
                    try db.execute(sql: "DROP TABLE \(Self.stagedImport)")
                }
                return result
            }
        } catch {
            throw HostSqlTransactionError.hostError(kind: CoreHostFailure.kind(for: error))
        }
    }

    private static func execute(_ payload: SqlStatement, in db: Database) throws -> SqlExecuteResult {
        let statement = try prepare(payload, in: db)
        let changes = db.totalChangesCount
        let previousRowId = db.lastInsertedRowID
        let insert = CoreInsertObserver()
        db.add(transactionObserver: insert)
        defer { db.remove(transactionObserver: insert) }
        try statement.execute()
        let affected = db.totalChangesCount == changes ? 0 : db.changesCount
        let lastRowId = db.lastInsertedRowID
        return SqlExecuteResult(
            lastInsertRowId: affected > 0 && (lastRowId != previousRowId || insert.rows.contains(lastRowId)) ? String(lastRowId) : nil,
            rowsAffected: Int64(affected)
        )
    }

    private static let replyBudget = 8 * 1024 * 1024
    private static let transactionControl: Set<String> = ["BEGIN", "COMMIT", "END", "ROLLBACK", "SAVEPOINT", "RELEASE"]
    private static let leadingSQL = try! NSRegularExpression(
        pattern: #"\A(?:[\s;\uFEFF]+|--[^\n]*|/\*[\s\S]*?\*/)*([A-Za-z]+)"#
    )

    private static func validate(_ sql: String) throws {
        guard !sql.utf8.contains(0),
              let match = leadingSQL.firstMatch(in: sql, range: NSRange(sql.startIndex..., in: sql)),
              let verb = Range(match.range(at: 1), in: sql),
              !transactionControl.contains(sql[verb].uppercased())
        else { throw CoreHostFailure(.other) }
    }

    private static func prepare(_ payload: SqlStatement, in db: Database) throws -> Statement {
        try validate(payload.sql)
        let statement = try db.makeStatement(sql: payload.sql)
        // Let GRDB validate the parameter count and bind ordinary values.
        // Rebind TEXT with SQLite's explicit byte count for embedded NULs.
        try statement.setArguments(StatementArguments(try payload.params.map { param -> DatabaseValue in
            switch param {
            case .rpcNull, .text: return .null
            case .int(let value):
                guard let integer = Int64(value), String(integer) == value else { throw CoreHostFailure(.other) }
                return integer.databaseValue
            case .real(let value):
                guard value.isFinite else { throw CoreHostFailure(.other) }
                return value.databaseValue
            case .blobBase64(let value):
                guard let data = Data(base64Encoded: value) else { throw CoreHostFailure(.other) }
                return data.databaseValue
            }
        }))
        for (index, param) in payload.params.enumerated() {
            guard case .text(let text) = param else { continue }
            let code = text.withCString { bytes in
                sqlite3_bind_text64(statement.sqliteStatement, CInt(index + 1), bytes,
                                    UInt64(text.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self), UInt8(SQLITE_UTF8))
            }
            guard code == SQLITE_OK else { throw CoreHostFailure(.other) }
        }
        return statement
    }

    private static func consume(_ size: Int, from budget: inout Int) throws {
        guard size <= budget else { throw CoreHostFailure(.other) }
        budget -= size
    }

    private static func value(_ statement: SQLiteStatement, column: CInt, budget: inout Int) throws -> SqlValue {
        try consume(64, from: &budget)
        switch sqlite3_column_type(statement, column) {
        case SQLITE_NULL: return .rpcNull
        case SQLITE_INTEGER: return .int(value: String(sqlite3_column_int64(statement, column)))
        case SQLITE_FLOAT:
            let value = sqlite3_column_double(statement, column)
            guard value.isFinite else { throw CoreHostFailure(.other) }
            return .real(value: value)
        case SQLITE_TEXT:
            guard let bytes = sqlite3_column_text(statement, column) else { throw CoreHostFailure(.other) }
            let size = Int(sqlite3_column_bytes(statement, column))
            try consume(6 * size, from: &budget)
            return .text(value: String(decoding: UnsafeBufferPointer(start: bytes, count: size), as: UTF8.self))
        case SQLITE_BLOB:
            let bytes = sqlite3_column_blob(statement, column)
            let size = Int(sqlite3_column_bytes(statement, column))
            try consume(2 * size, from: &budget)
            guard size > 0 else { return .blobBase64(value: "") }
            guard let bytes else { throw CoreHostFailure(.other) }
            return .blobBase64(value: Data(bytes: bytes, count: size).base64EncodedString())
        default: throw CoreHostFailure(.other)
        }
    }

}

private final class CoreInsertObserver: TransactionObserver {
    private(set) var rows: Set<Int64> = []

    func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
        if case .insert = eventKind { return true }
        return false
    }

    func databaseDidChange(with event: DatabaseEvent) {
        if event.kind == .insert { rows.insert(event.rowID) }
    }

    func databaseDidCommit(_ db: Database) {}
    func databaseDidRollback(_ db: Database) {}
}
