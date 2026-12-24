import { describe, expect, it } from "vitest";
import {
  addHistory,
  applyHistoryPull,
  applyHistoryPush,
  clearHistory,
  decodeHistoryPull,
  emptyHistoryDocument,
  type HistoryDocument,
  type HistoryPushRequest,
  historySong,
  importHistory,
  limitHistory,
  parseHistoryDocument,
  pendingHistoryPush,
  rebaseHistory,
  removeHistory,
  replaceHistorySongs,
} from "./history.ts";

const song = (id: string) => ({ ...historySong({ id })!, title: id });

/** The servers' rules, as the Rust and Worker tests check them. */
class Server {
  revision = 0;
  limit = 100;
  clearedAt = 0;
  removed = new Set<string>();
  listens = new Map<
    string,
    { playedAt: number; song: ReturnType<typeof song>; revision: number }
  >();

  push(request: HistoryPushRequest) {
    const revision = ++this.revision;
    this.limit = Math.max(
      request.limit ?? this.limit,
      request.limitAtLeast ?? 0,
    );
    this.clearedAt = Math.max(this.clearedAt, request.clearedAt ?? 0);
    for (const [id, { playedAt }] of this.listens) {
      if (playedAt <= this.clearedAt) this.listens.delete(id);
    }
    for (const id of request.removed) {
      this.removed.add(id);
      this.listens.delete(id);
    }
    const added = request.added.map(({ eventId, playedAt, song, replaces }) => {
      const stored = this.listens.get(eventId);
      if (!stored && (this.removed.has(eventId) || playedAt <= this.clearedAt))
        return { eventId, playedAt, status: "removed" as const };
      if (!stored || replaces)
        this.listens.set(eventId, { playedAt, song, revision });
      return { eventId, playedAt, status: "stored" as const };
    });
    for (const id of this.ids().slice(this.limit)) this.listens.delete(id);
    return { added, limit: this.limit, latestRevision: revision };
  }

  ids() {
    return [...this.listens]
      .sort(([, a], [, b]) => b.playedAt - a.playedAt)
      .map(([id]) => id);
  }

  pull(after: number) {
    return decodeHistoryPull({
      entries: this.ids().flatMap((eventId) => {
        const { revision, ...listen } = this.listens.get(eventId)!;
        return revision > after ? [{ eventId, ...listen }] : [];
      }),
      eventIds: this.ids(),
      limit: this.limit,
      latestRevision: this.revision,
    })!;
  }
}

function sync(server: Server, start: HistoryDocument, scope = "server") {
  let doc = rebaseHistory(start, scope);
  for (;;) {
    const request = pendingHistoryPush(doc);
    if (!request) break;
    doc = applyHistoryPush(doc, request, server.push(request));
  }
  return applyHistoryPull(doc, server.pull(doc.cursor), (sent) => sent);
}

const played = (...times: number[]) =>
  times.reduce(
    (doc, time) =>
      addHistory(doc, {
        eventId: `e${time}`,
        playedAt: time,
        song: song(`s${time}`),
      }),
    emptyHistoryDocument(),
  );
const ids = (doc: HistoryDocument) => doc.entries.map((e) => e.eventId);

describe("play history sync", () => {
  it("joins the histories of two devices by time", () => {
    const server = new Server();
    let a = sync(server, played(1, 3));
    const b = sync(server, played(2, 4));
    a = sync(server, a);
    expect(ids(a)).toEqual(["e4", "e3", "e2", "e1"]);
    expect(ids(b)).toEqual(ids(a));
    expect(pendingHistoryPush(a)).toBeNull();
  });

  it("removes and clears everywhere, but not what was played later", () => {
    const server = new Server();
    let a = sync(server, played(1, 2, 3));
    let b = sync(server, emptyHistoryDocument());
    a = sync(server, removeHistory(a, ["e2"]));
    b = sync(server, b);
    expect(ids(b)).toEqual(["e3", "e1"]);

    // Cleared offline at 5, while the other device plays at 6.
    a = clearHistory(a, 5);
    b = sync(
      server,
      addHistory(b, { eventId: "e6", playedAt: 6, song: song("s6") }),
    );
    a = sync(server, a);
    b = sync(server, b);
    expect(ids(a)).toEqual(["e6"]);
    expect(ids(b)).toEqual(["e6"]);
  });

  it("does not bring back a listen whose push went unanswered", () => {
    const server = new Server();
    const doc = rebaseHistory(played(1), "server");
    server.push(pendingHistoryPush(doc)!);
    const b = sync(server, emptyHistoryDocument());
    sync(server, removeHistory(b, ["e1"]));
    expect(ids(sync(server, doc))).toEqual([]);
  });

  it("keeps one limit for the account and loses nothing on joining", () => {
    const server = new Server();
    const times = Array.from({ length: 150 }, (_, i) => i + 1);
    const long = limitHistory(emptyHistoryDocument(), 200);
    let a = times.reduce(
      (doc, time) =>
        addHistory(doc, {
          eventId: `e${time}`,
          playedAt: time,
          song: song(`s${time}`),
        }),
      long,
    );
    // A limit set before the account was joined only raises the account's.
    a = sync(server, rebaseHistory(a, "server"));
    expect(a.entries).toHaveLength(150);
    let b = sync(server, emptyHistoryDocument());
    expect(b.limit).toBe(200);
    expect(b.entries).toHaveLength(150);

    b = sync(server, limitHistory(b, 10));
    a = sync(server, a);
    expect(a.limit).toBe(10);
    expect(ids(a)).toEqual(ids(b));
    expect(a.entries).toHaveLength(10);
  });

  it("puts the library's copy in place on the other devices", () => {
    const server = new Server();
    let a = sync(server, played(1));
    const b = sync(server, emptyHistoryDocument());
    a = replaceHistorySongs(a, new Map([["e1", song("copy")]]));
    a = sync(server, a);
    expect(a.entries[0].state).toBe("synced");
    expect(sync(server, b).entries[0].song.id).toBe("copy");
  });

  it("takes in a history without times in its order", () => {
    let next = 0;
    const doc = importHistory(
      emptyHistoryDocument(),
      [
        { song: song("new") },
        { song: song("timed"), eventId: "t", playedAt: 5000 },
        { song: song("old") },
      ],
      10_000,
      () => `id${next++}`,
    );
    expect(doc.entries.map((entry) => entry.song.id)).toEqual([
      "new",
      "timed",
      "old",
    ]);
    expect(new Set(ids(doc)).size).toBe(3);
  });

  it("reads back what it stores and drops what is malformed", () => {
    const doc = sync(new Server(), played(1, 2));
    const stored = JSON.parse(JSON.stringify(doc));
    expect(parseHistoryDocument(stored, historySong)).toEqual(doc);
    stored.entries.push({ eventId: "x" }, null);
    expect(parseHistoryDocument(stored, historySong)).toEqual(doc);
    expect(parseHistoryDocument(null, historySong).entries).toEqual([]);
  });
});
