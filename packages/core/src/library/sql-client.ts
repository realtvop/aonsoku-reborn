import { Context, Effect, Layer, Schema } from "effect";
import { HostSql, type SqlStatement, type SqlValue } from "../host/index.ts";

type SqlParameter = string | number | bigint | boolean | null;

export function sqlValue(value: SqlParameter): SqlValue {
  if (value === null) return { _tag: "null" };
  if (typeof value === "string") return { _tag: "text", value };
  if (typeof value === "boolean")
    return { _tag: "int", value: value ? "1" : "0" };
  return typeof value === "bigint" || Number.isSafeInteger(value)
    ? { _tag: "int", value: String(value) }
    : { _tag: "real", value };
}

export function statement(
  sql: string,
  ...params: readonly SqlParameter[]
): SqlStatement {
  return { sql, params: params.map(sqlValue) };
}

class SqlDecodeError extends Schema.TaggedError<SqlDecodeError>()(
  "SqlDecodeError",
  {},
) {}

function makeSqlClient(host: HostSql["Service"]) {
  return {
    query: <S extends Schema.Decoder<unknown, never>>(
      request: SqlStatement,
      row: S,
    ) =>
      host.query(request).pipe(
        Effect.flatMap(({ columns, rows }) =>
          Effect.try({
            try: () => {
              const decode = Schema.decodeUnknownSync(row);
              return rows.map((values) =>
                decode(
                  Object.fromEntries(
                    columns.map((column, i) => {
                      const cell = values[i];
                      if (cell._tag === "int") {
                        const number = Number(cell.value);
                        if (!Number.isSafeInteger(number))
                          throw new SqlDecodeError();
                        return [column, number];
                      }
                      return [column, cell._tag === "null" ? null : cell.value];
                    }),
                  ),
                ),
              );
            },
            catch: () => new SqlDecodeError(),
          }),
        ),
      ),
    // Once dispatched, writes must finish before the session can erase its DB.
    execute: (request: SqlStatement) =>
      Effect.uninterruptible(host.execute(request)),
    transaction: (requests: readonly SqlStatement[]) =>
      Effect.uninterruptible(host.withTransaction(requests)),
  };
}

export class CoreSqlClient extends Context.Service<
  CoreSqlClient,
  ReturnType<typeof makeSqlClient>
>()("@aonsoku/core/CoreSqlClient") {
  static readonly layer = Layer.effect(
    CoreSqlClient,
    Effect.map(HostSql, makeSqlClient),
  );
}
