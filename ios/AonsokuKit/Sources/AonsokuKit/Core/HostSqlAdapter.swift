import AonsokuCoreGenerated
import Foundation
import GRDB

public struct HostSqlAdapter: Sendable {
    private let writer: any DatabaseWriter

    public init(writer: any DatabaseWriter) { self.writer = writer }

    public func sqlExecute(_ payload: SqlStatement) async throws -> SqlExecuteResult {
        do { return try await writer.write { try Self.execute(payload, in: $0) } }
        catch { throw HostSqlExecuteError.hostError(kind: CoreHostFailure.kind(for: error)) }
    }

    public func sqlQuery(_ payload: SqlStatement) async throws -> SqlQueryResult {
        do {
            return try await writer.read { db in
                let statement = try db.makeStatement(sql: payload.sql)
                let rows = try Row.fetchCursor(statement, arguments: Self.arguments(payload.params))
                var result: [[SqlValue]] = []
                while let row = try rows.next() {
                    result.append(try row.databaseValues.map(Self.value))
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
                try payload.statements.map { try Self.execute($0, in: db) }
            }
        } catch {
            throw HostSqlTransactionError.hostError(kind: CoreHostFailure.kind(for: error))
        }
    }

    private static func execute(_ payload: SqlStatement, in db: Database) throws -> SqlExecuteResult {
        let statement = try db.makeStatement(sql: payload.sql)
        let changes = db.totalChangesCount
        let previousRowId = db.lastInsertedRowID
        let insert = CoreInsertObserver()
        db.add(transactionObserver: insert)
        defer { db.remove(transactionObserver: insert) }
        try statement.execute(arguments: arguments(payload.params))
        let affected = db.totalChangesCount == changes ? 0 : db.changesCount
        let lastRowId = db.lastInsertedRowID
        return SqlExecuteResult(
            lastInsertRowId: affected > 0 && (lastRowId != previousRowId || insert.rows.contains(lastRowId)) ? lastRowId : nil,
            rowsAffected: Int64(affected)
        )
    }

    private static func arguments(_ params: [SqlValue]) throws -> StatementArguments {
        StatementArguments(try params.map { param -> DatabaseValue in
            switch param {
            case .rpcNull: return .null
            case .int(let value): return value.databaseValue
            case .real(let value):
                guard value.isFinite else { throw CoreHostFailure(.other) }
                return value.databaseValue
            case .text(let value): return value.databaseValue
            case .blobBase64(let value):
                guard let data = Data(base64Encoded: value) else { throw CoreHostFailure(.other) }
                return data.databaseValue
            }
        })
    }

    private static func value(_ value: DatabaseValue) throws -> SqlValue {
        switch value.storage {
        case .null: return .rpcNull
        case .int64(let value): return .int(value: value)
        case .double(let value):
            guard value.isFinite else { throw CoreHostFailure(.other) }
            return .real(value: value)
        case .string(let value): return .text(value: value)
        case .blob(let value): return .blobBase64(value: value.base64EncodedString())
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
