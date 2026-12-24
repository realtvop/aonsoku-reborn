/**
 * YouTube Music for the Aonsoku Companion Server: search, pages and radios,
 * without an account or, with uploaded cookies, as the listener's; and, only
 * for a signed-in listener, what Explore shows: the home page, new releases
 * and stations. It only finds music; the manifest's
 * `mediaFrom` hands playing and downloading to the yt-dlp plugin, whose ids
 * for YouTube are the same.
 */
import { AccountFile } from "./account";
import { Client } from "./client";
import {
  artistRadio,
  artwork,
  continuation,
  find,
  type Item,
  isWholeList,
  item,
  parseHeader,
  parseList,
  parseQueue,
  parseShelves,
  type Section,
  type Shelf,
  VIDEO_ID,
} from "./parse";
import {
  type CallContext,
  PluginError,
  reportStatus,
  runPlugin,
} from "./protocol";
import { Radios } from "./radio";

/** Pages of the home page Explore gets; each holds about three sections. */
const HOME_PAGES = 4;
const STATIONS = 20;
/** Songs one length request may name. */
const QUEUE_BATCH = 50;
const NEW_ALBUMS = "FEmusic_new_releases_albums";
const NEW_VIDEOS = "FEmusic_new_releases_videos";

/** The search page's own filters: songs, albums, community playlists. */
const FILTERS: Record<string, string> = {
  track: "EgWKAQIIAWoSEAUQCRAOEAMQBBAKEBAQFRAR",
  album: "EgWKAQIYAWoSEAUQCRAOEAMQBBAKEBAQFRAR",
  playlist: "EgeKAQQoAEABahIQBRAJEA4QAxAEEAoQEBAVEBE%3D",
};

let region = "US";
let account = new AccountFile(null);
let client = new Client({
  region,
  language: "en",
  proxy: null,
  account,
});

const radios = new Radios({
  start: (stationId, signal) => startRadio(stationId, signal),
  more: async (token, signal) =>
    parseQueue(await client.more("next", token, signal)),
  songRadio: (videoId, signal) => songRadio(videoId, signal),
});

// --- Artwork ---------------------------------------------------------------

const covers = new Map<string, string>();

/** Keeps the covers of items on their way to the app, which asks by id. */
function remember(items: Item[]): Item[] {
  for (const { externalId, artworkUrl } of items) {
    if (!artworkUrl) continue;
    covers.delete(externalId);
    covers.set(externalId, artworkUrl);
  }
  while (covers.size > 5000) {
    const oldest = covers.keys().next().value;
    if (oldest === undefined) break;
    covers.delete(oldest);
  }
  return items;
}

async function cover(params: Record<string, unknown>, context: CallContext) {
  const id = String(params.externalId ?? "");
  const known = covers.get(id);
  if (known) return { url: known };
  // Forgotten since a restart: ask for the item again.
  if (VIDEO_ID.test(id)) {
    const [track] = parseQueue(await client.queue([id], context.signal)).tracks;
    const url =
      track?.artworkUrl ?? `https://i.ytimg.com/vi/${id}/hqdefault.jpg`;
    covers.set(id, url);
    return { url };
  }
  const browseId = id.startsWith("artist:")
    ? id.slice("artist:".length)
    : pageId(id);
  if (!browseId) return null;
  const page = await client.browse(browseId, null, context.signal);
  const url = parseHeader(page)?.artworkUrl ?? artwork(page.background);
  if (!url) return null;
  covers.set(id, url);
  return { url };
}

/** The page of an album, artist or playlist id; null for anything else. */
function pageId(externalId: string): string | null {
  if (/^(MPREb_|UC)[\w-]+$/.test(externalId)) return externalId;
  if (/^(PL|OLAK5uy_|RD)[\w-]+$/.test(externalId)) return `VL${externalId}`;
  // The account's liked songs.
  if (externalId === "LM") return "VLLM";
  return null;
}

// --- Lengths ---------------------------------------------------------------

/**
 * Adds the lengths that most shelves leave out: without one the server
 * cannot tell whether the library has a song. Failing leaves them out.
 */
async function withLengths(items: Item[], signal: AbortSignal) {
  const missing = [
    ...new Set(
      items.flatMap((entry) =>
        entry.type === "track" && entry.durationSec === null
          ? [entry.externalId]
          : [],
      ),
    ),
  ];
  const batches: string[][] = [];
  for (let start = 0; start < missing.length; start += QUEUE_BATCH) {
    batches.push(missing.slice(start, start + QUEUE_BATCH));
  }
  const answers = await Promise.all(
    batches.map((ids) =>
      client
        .queue(ids, signal)
        .then((page) => parseQueue(page).tracks)
        .catch(() => []),
    ),
  );
  const lengths = new Map(
    answers.flat().map((track) => [track.externalId, track.durationSec]),
  );
  return items.map((entry) =>
    entry.type === "track" && entry.durationSec === null
      ? { ...entry, durationSec: lengths.get(entry.externalId) ?? null }
      : entry,
  );
}

async function finish(sections: Section[], signal: AbortSignal) {
  const items = await withLengths(
    sections.flatMap((section) => section.items),
    signal,
  );
  remember(items);
  let start = 0;
  return sections.map((section) => {
    const end = start + section.items.length;
    const own = items.slice(start, end);
    start = end;
    return { ...section, items: own };
  });
}

// --- Feeds -----------------------------------------------------------------

/** See all pages this plugin can show as one list. */
const LISTS = /^(VL[\w-]+|FEmusic_new_releases_(albums|videos))$/;

function toSections(shelves: Shelf[], prefix: string, limit: number) {
  return shelves.map(
    ({ link, items, ...shelf }, index): Section => ({
      ...shelf,
      id: `${prefix}-${index}`,
      items: items.slice(0, limit),
      more: link && LISTS.test(link.browseId) ? link.browseId : null,
    }),
  );
}

async function home(signal: AbortSignal): Promise<Shelf[]> {
  let page = await client.browse("FEmusic_home", null, signal);
  const shelves = parseShelves(page);
  for (let count = 1; count < HOME_PAGES; count++) {
    const token = continuation(page);
    if (!token) break;
    try {
      page = await client.more("browse", token, signal);
    } catch (error) {
      if (signal.aborted) throw error;
      break;
    }
    shelves.push(...parseShelves(page));
  }
  // New releases have a feed of their own.
  return shelves.filter(
    ({ link }) =>
      link?.browseId !== NEW_ALBUMS && link?.browseId !== NEW_VIDEOS,
  );
}

/**
 * What Explore shows is for the account: without one that works, YouTube's
 * public pages would take its place, so there is an error instead.
 */
async function asListener<T>(
  signal: AbortSignal,
  load: () => Promise<T>,
): Promise<T> {
  if (!(await account.get())) {
    throw new PluginError(
      "UNAUTHORIZED",
      account.isSet ? NO_SIGN_IN : SIGN_IN_FIRST,
    );
  }
  // Not asked yet, or refused before: the cookies may have been renewed.
  if (!client.signedIn) await client.accountMenu(signal);
  const loaded = client.signedIn ? await load() : null;
  // The sign-in may also have ended with this very page.
  if (loaded === null || !client.signedIn) {
    throw new PluginError("UNAUTHORIZED", REFUSED);
  }
  return loaded;
}

async function feed(params: Record<string, unknown>, context: CallContext) {
  const { signal } = context;
  const limit = Math.min(Math.max(Number(params.limit) || 50, 1), 200);
  const cursor = typeof params.cursor === "string" ? params.cursor : null;
  if (cursor) return seeAll(cursor, signal);

  let shelves: Shelf[];
  if (params.feed === "for-you") {
    shelves = await home(signal);
  } else if (params.feed === "new-releases") {
    const explore = await client.browse("FEmusic_explore", null, signal);
    shelves = parseShelves(explore).filter(
      ({ link }) =>
        link?.browseId === NEW_ALBUMS || link?.browseId === NEW_VIDEOS,
    );
  } else {
    throw new PluginError("NOT_FOUND", "No such feed");
  }
  return {
    sections: await finish(
      toSections(shelves, String(params.feed), limit),
      signal,
    ),
    nextCursor: null,
  };
}

async function seeAll(browseId: string, signal: AbortSignal) {
  if (!LISTS.test(browseId)) {
    throw new PluginError("INVALID_INPUT", "Unknown page");
  }
  const page = await client.browse(browseId, null, signal);
  const items = parseList(page);
  const title = parseHeader(page)?.title ?? parseHeading(page) ?? "";
  const section: Section = {
    id: browseId,
    title,
    subtitle: null,
    layout: items.every(({ type }) => type === "track") ? "list" : "grid",
    items,
    more: null,
  };
  return {
    title: title || null,
    sections: await finish([section], signal),
    nextCursor: null,
  };
}

/** The title of a page that is a plain grid. */
function parseHeading(page: Record<string, unknown>): string | null {
  const header = find(page.header, "title") as
    | { runs?: { text?: string }[] }
    | undefined;
  return header?.runs?.map((run) => run.text ?? "").join("") || null;
}

// --- Search ----------------------------------------------------------------

async function search(params: Record<string, unknown>, context: CallContext) {
  const query = String(params.query ?? "").trim();
  const type = String(params.type ?? "track");
  // Links are for the plugin that downloads them.
  if (!query || !FILTERS[type] || /^https?:\/\//i.test(query)) {
    return { items: [] };
  }
  const limit = Math.min(Math.max(Number(params.limit) || 20, 1), 50);
  const page = await client.search(query, FILTERS[type], context.signal);
  const items = parseList(page).filter((entry) => entry.type === type);
  return {
    items: remember(await withLengths(items.slice(0, limit), context.signal)),
  };
}

// --- Pages -----------------------------------------------------------------

async function lookup(params: Record<string, unknown>, context: CallContext) {
  const externalId = String(params.externalId ?? "");
  const { signal } = context;
  const id = pageId(externalId);
  if (!id) throw new PluginError("NOT_FOUND", "Nothing has this id");
  if (params.kind === "album") return album(id, signal);
  if (params.kind === "artist") return artist(id, signal);
  return playlist(externalId, signal);
}

function trackList(items: Item[]): Section {
  return {
    id: "tracks",
    title: "Songs",
    subtitle: null,
    layout: "list",
    items,
    more: null,
  };
}

async function album(id: string, signal: AbortSignal) {
  const page = await client.browse(id, null, signal);
  const header = parseHeader(page);
  if (!header) throw new PluginError("NOT_FOUND", "Nothing has this id");
  // The page itself links songs to their music videos, which are other
  // recordings at times; the album's playlist has the album's own audio.
  const audio = header.playlistId
    ? await client
        .browse(`VL${header.playlistId}`, null, signal)
        .then(parseList)
        .catch(() => [])
    : [];
  const listed = parseList(page).filter(({ type }) => type === "track");
  const own = audio.filter(({ type }) => type === "track");
  const tracks = (own.length >= listed.length ? own : listed).map(
    (track, index): Item => ({
      ...track,
      artist: track.artist ?? header.artist,
      artistId: track.artistId ?? header.artistId,
      album: header.title,
      albumId: id,
      artworkUrl: header.artworkUrl ?? track.artworkUrl,
      trackNumber: index + 1,
    }),
  );
  const result = item({
    externalId: id,
    type: "album",
    title: header.title,
    artist: header.artist,
    artistId: header.artistId,
    artworkUrl: header.artworkUrl,
    releaseDate: header.year,
    description: header.description,
    sourceUrl: header.playlistId
      ? `https://music.youtube.com/playlist?list=${header.playlistId}`
      : null,
  });
  remember([result]);
  return {
    item: { ...result, trackCount: tracks.length },
    sections: await finish([trackList(tracks)], signal),
  };
}

async function playlist(externalId: string, signal: AbortSignal) {
  const page = await client.browse(`VL${externalId}`, null, signal);
  const header = parseHeader(page);
  if (!header) throw new PluginError("NOT_FOUND", "Nothing has this id");
  const tracks = parseList(page).filter(({ type }) => type === "track");
  const result = item({
    externalId,
    type: "playlist",
    title: header.title,
    artist: header.artist,
    artworkUrl: header.artworkUrl,
    description: header.description,
    sourceUrl: `https://music.youtube.com/playlist?list=${externalId}`,
  });
  remember([result]);
  return {
    // The server tells by the count that no song is missing.
    item: { ...result, trackCount: isWholeList(page) ? tracks.length : null },
    sections: await finish([trackList(tracks)], signal),
  };
}

async function artist(id: string, signal: AbortSignal) {
  const page = await client.browse(id, null, signal);
  const header = parseHeader(page);
  if (!header) throw new PluginError("NOT_FOUND", "Nothing has this id");
  // Its shelves hold ten items at most; the lists behind them hold all.
  const shelves = await Promise.all(
    parseShelves(page).map(async (shelf): Promise<Shelf> => {
      const { link } = shelf;
      if (!link || !/^(MPAD|VLOLAK5uy_)/.test(link.browseId)) return shelf;
      const all = await client
        .browse(link.browseId, link.params, signal)
        .then(parseList)
        .catch(() => []);
      return all.length > shelf.items.length ? { ...shelf, items: all } : shelf;
    }),
  );
  const result = item({
    externalId: id,
    type: "artist",
    title: header.title,
    artworkUrl: header.artworkUrl,
    description: header.description,
  });
  remember([result]);
  const sections = toSections(shelves, "artist", 100).map((section) => ({
    ...section,
    more: null,
    items: section.items.map((entry) =>
      entry.type === "album" && !entry.artist
        ? { ...entry, artist: header.title, artistId: id }
        : entry,
    ),
  }));
  return { item: result, sections: await finish(sections, signal) };
}

// --- Stations --------------------------------------------------------------

/** The radios of the artists on the charts. */
async function stations(_: unknown, context: CallContext) {
  const page = await asListener(context.signal, () =>
    client.charts(context.signal),
  );
  const artists = parseShelves(page)
    .flatMap((shelf) => shelf.items)
    .filter(({ type }) => type === "artist")
    .slice(0, STATIONS);
  return {
    stations: remember(
      artists.map((entry) =>
        item({
          externalId: `artist:${entry.externalId}`,
          type: "station",
          title: entry.title,
          artworkUrl: entry.artworkUrl,
        }),
      ),
    ),
  };
}

async function songRadio(videoId: string, signal: AbortSignal) {
  return parseQueue(await client.next(`RDAMVM${videoId}`, videoId, signal));
}

/** Stations are `artist:<id>`, `song:<id>` or `playlist:<id>`. */
async function startRadio(stationId: string, signal: AbortSignal) {
  const [, kind, id] =
    /^(artist|song|playlist):([\w-]+)$/.exec(stationId) ?? [];
  if (kind === "song" && VIDEO_ID.test(id)) return songRadio(id, signal);
  if (kind === "playlist") {
    return parseQueue(await client.next(`RDAMPL${id}`, null, signal));
  }
  if (kind === "artist") {
    const radio = artistRadio(await client.browse(id, null, signal));
    if (radio) return parseQueue(await client.next(radio, null, signal));
  }
  throw new PluginError("NOT_FOUND", "This station does not exist");
}

async function stationNext(
  params: Record<string, unknown>,
  context: CallContext,
) {
  const history = Array.isArray(params.history)
    ? params.history.filter((id): id is string => typeof id === "string")
    : [];
  const { tracks, session } = await radios.next({
    stationId: String(params.stationId ?? ""),
    session: typeof params.session === "string" ? params.session : null,
    history,
    limit: Math.min(Math.max(Number(params.limit) || 8, 1), 50),
    signal: context.signal,
  });
  return { tracks: remember(tracks), session };
}

// --- Plugin ----------------------------------------------------------------

function httpProxy(value: unknown): string | null {
  if (typeof value !== "string" || !value.trim()) return null;
  try {
    const url = new URL(value.trim());
    if (url.protocol === "http:" || url.protocol === "https:") {
      return url.toString();
    }
  } catch {
    // Said below.
  }
  console.error("The proxy setting is not an http(s) address; ignoring it");
  return null;
}

const NO_SIGN_IN =
  "The cookies.txt holds no valid YouTube sign-in; export it again from music.youtube.com while signed in";
const REFUSED =
  "YouTube no longer accepts the cookies, so there are no recommendations; export them again";
const SIGN_IN_FIRST =
  "Sign in with a cookies.txt in the plugin's settings to see recommendations";

async function health() {
  const signIn = await account.get();
  const problem =
    client.lastError ??
    (account.isSet && !signIn ? NO_SIGN_IN : null) ??
    (client.signedIn === false ? REFUSED : null);
  if (problem) return { status: "degraded" as const, message: problem };
  const state = !signIn
    ? "Not signed in"
    : client.signedIn
      ? "Signed in"
      : "Sign-in not used yet";
  return { status: "healthy" as const, message: `${state} · ${region}` };
}

async function checkSignIn(signal: AbortSignal) {
  if (!account.isSet) {
    return { ok: false, message: "No cookies.txt uploaded yet." };
  }
  if (!(await account.get())) return { ok: false, message: `${NO_SIGN_IN}.` };
  const menu = await client.accountMenu(signal);
  if (!client.signedIn) return { ok: false, message: `${REFUSED}.` };
  const name = find(menu, "accountName") as
    | { runs?: { text?: string }[] }
    | undefined;
  const text = name?.runs?.map((run) => run.text ?? "").join("");
  return { ok: true, message: text ? `Signed in as ${text}.` : "Signed in." };
}

const setting = (value: unknown, pattern: RegExp, fallback: string) =>
  typeof value === "string" && pattern.test(value.trim())
    ? value.trim()
    : fallback;

await runPlugin({
  initialize: ({ settings }) => {
    account = new AccountFile(
      typeof settings.cookies === "string" ? settings.cookies : null,
    );
    region = setting(settings.region, /^[a-z]{2}$/i, "US").toUpperCase();
    client = new Client({
      region,
      language: setting(
        settings.language,
        /^[a-z]{2,3}(-[a-z0-9]{2,4})?$/i,
        "en",
      ),
      proxy: httpProxy(settings.proxy),
      account,
      onSignIn: () => {
        health()
          .then(({ status, message }) => reportStatus(status, message))
          .catch(() => {});
      },
    });
  },
  // The last call's outcome, so checking health asks YouTube nothing.
  health,
  feed: (params, context) =>
    asListener(context.signal, () => feed(params, context)),
  search,
  lookup,
  stations,
  stationNext,
  artwork: cover,
  action: async (params, context) => {
    if (params.action === "check_sign_in") return checkSignIn(context.signal);
    if (params.action !== "check") {
      throw new PluginError(
        "NOT_FOUND",
        `Unknown action ${String(params.action)}`,
      );
    }
    const page = await client.browse("FEmusic_home", null, context.signal);
    const count = parseShelves(page).length;
    return count > 0
      ? { ok: true, message: `YouTube Music answers for ${region}.` }
      : {
          ok: false,
          message:
            "YouTube Music answered, but with nothing this plugin reads.",
        };
  },
});
