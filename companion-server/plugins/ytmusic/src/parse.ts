/**
 * Reads YouTube Music's answers, which describe a page's layout: shelves of
 * items whose texts are runs, some linking to an artist or album. Items are
 * told apart by those links, never by their words, which are translated.
 */
import type { Json } from "./client";

/** An item as the server takes it (its `providers/types.ts`). */
export interface Item {
  externalId: string;
  type: "track" | "album" | "playlist" | "artist" | "station";
  title: string;
  artist: string | null;
  album: string | null;
  durationSec: number | null;
  artworkUrl: string | null;
  sourceUrl: string | null;
  qualityHint: string | null;
  supportsInstantPreview: boolean;
  artistId: string | null;
  albumId: string | null;
  releaseDate: string | null;
  trackNumber: number | null;
  description: string | null;
}

export interface Section {
  id: string;
  title: string;
  subtitle: string | null;
  layout: "shelf" | "grid" | "list" | "chart";
  items: Item[];
  /** The page its See all opens. */
  more: string | null;
}

/** The page a shelf's button opens. */
export interface Link {
  browseId: string;
  params: string | null;
}

export interface Shelf extends Omit<Section, "id" | "more"> {
  link: Link | null;
}

export const VIDEO_ID = /^[\w-]{11}$/;

function object(value: unknown): Json {
  return value && typeof value === "object" && !Array.isArray(value)
    ? (value as Json)
    : {};
}

const list = (value: unknown): unknown[] => (Array.isArray(value) ? value : []);

/** The value at a path of object keys. */
function at(value: unknown, ...keys: string[]): unknown {
  let current = value;
  for (const key of keys) current = object(current)[key];
  return current;
}

const string = (value: unknown): string | null =>
  typeof value === "string" && value !== "" ? value : null;

/** Every value under `key`, in document order; not inside a match. */
export function* findAll(value: unknown, key: string): Generator<unknown> {
  if (Array.isArray(value)) {
    for (const entry of value) yield* findAll(entry, key);
  } else if (value && typeof value === "object") {
    for (const [name, entry] of Object.entries(value)) {
      if (name === key) yield entry;
      else yield* findAll(entry, key);
    }
  }
}

export function find(value: unknown, key: string): unknown {
  for (const match of findAll(value, key)) return match;
  return undefined;
}

interface Run {
  text: string;
  browseId: string | null;
  page: string | null;
}

function pageType(endpoint: unknown): string | null {
  return string(
    at(
      endpoint,
      "browseEndpointContextSupportedConfigs",
      "browseEndpointContextMusicConfig",
      "pageType",
    ),
  );
}

function runs(value: unknown): Run[] {
  return list(at(value, "runs")).map((run) => {
    const endpoint = at(run, "navigationEndpoint", "browseEndpoint");
    return {
      text: String(at(run, "text") ?? ""),
      browseId: string(at(endpoint, "browseId")),
      page: pageType(endpoint),
    };
  });
}

export function text(value: unknown): string | null {
  return (
    runs(value)
      .map((run) => run.text)
      .join("")
      .trim() || null
  );
}

const isArtist = (run: Run) =>
  run.page === "MUSIC_PAGE_TYPE_ARTIST" ||
  run.page === "MUSIC_PAGE_TYPE_USER_CHANNEL";
const isAlbum = (run: Run) => run.page === "MUSIC_PAGE_TYPE_ALBUM";

/** Splits a line such as "Artist • Album • 3:45" at its dots. */
function groups(line: Run[]): Run[][] {
  const out: Run[][] = [[]];
  for (const run of line) {
    if (run.text.trim() === "•") out.push([]);
    else out[out.length - 1].push(run);
  }
  return out.filter((group) => group.some((run) => run.text.trim()));
}

const textOf = (group: Run[]) =>
  group
    .map((run) => run.text)
    .join("")
    .trim();

/** Seconds of "3:45" or "1:02:03", or null. */
export function seconds(value: string | null): number | null {
  if (!value || !/^\d+(:\d{2}){1,2}$/.test(value.trim())) return null;
  return value
    .trim()
    .split(":")
    .reduce((total, part) => total * 60 + Number(part), 0);
}

/** The year of "2013", "2013年" or "2013년", or null. */
const yearOf = (value: string): string | null =>
  /^((?:19|20)\d{2})\p{L}?$/u.exec(value)?.[1] ?? null;

/** What an item's second line says. */
function details(lines: Run[][]) {
  const parts = lines.flatMap(groups);
  const artists = parts.find((group) => group.some(isArtist));
  const album = parts.flat().find(isAlbum);
  const words = parts.map(textOf);
  return {
    artist: artists ? textOf(artists) : null,
    artistId: artists?.find(isArtist)?.browseId ?? null,
    album: album?.text.trim() ?? null,
    albumId: album?.browseId ?? null,
    durationSec: words.map(seconds).find((value) => value !== null) ?? null,
    year: words.map(yearOf).find((value) => value !== null) ?? null,
    /** The parts that are neither a length nor a year. */
    rest: words.filter(
      (word) => yearOf(word) === null && seconds(word) === null,
    ),
    line: words.join(" • ") || null,
  };
}

/** The largest thumbnail; Google's image host makes any size on request. */
export function artwork(value: unknown): string | null {
  const url = string(
    at(list(find(value, "thumbnails")).at(-1), "url") as unknown,
  );
  if (!url) return null;
  return /^https:\/\/(lh3|yt3)\.(googleusercontent|ggpht)\.com\//.test(url)
    ? url.replace(/=[^/=]*$/, "=w544-h544-l90-rj")
    : url;
}

export const songUrl = (videoId: string) =>
  `https://music.youtube.com/watch?v=${videoId}`;
export const playlistUrl = (playlistId: string) =>
  `https://music.youtube.com/playlist?list=${playlistId}`;

export function item(
  values: Partial<Item> & Pick<Item, "externalId" | "type" | "title">,
): Item {
  const track = values.type === "track";
  return {
    artist: null,
    album: null,
    durationSec: null,
    artworkUrl: null,
    sourceUrl: track ? songUrl(values.externalId) : null,
    qualityHint: track ? "opus-160k" : null,
    supportsInstantPreview: track,
    artistId: null,
    albumId: null,
    releaseDate: null,
    trackNumber: null,
    description: null,
    ...values,
  };
}

/** A tile or row of a shelf, or null for what the app has no page for. */
export function parseItem(raw: unknown): Item | null {
  const tile = object(at(raw, "musicTwoRowItemRenderer"));
  const row = object(at(raw, "musicResponsiveListItemRenderer"));
  const isTile = Object.keys(tile).length > 0;
  const source = isTile ? tile : row;
  const column = (value: unknown, kind: string) =>
    at(value, `musicResponsiveListItem${kind}ColumnRenderer`, "text");
  const flex = list(row.flexColumns).map((value) => column(value, "Flex"));
  const fixed = list(row.fixedColumns).map((value) => column(value, "Fixed"));

  const titleText = isTile ? tile.title : flex[0];
  const title = text(titleText);
  if (!title) return null;
  const about = details(
    (isTile ? [tile.subtitle] : [...flex.slice(1), ...fixed]).map(runs),
  );
  const artworkUrl = artwork(source.thumbnailRenderer ?? source.thumbnail);
  const play = find(
    source.thumbnailOverlay ?? source.overlay,
    "playNavigationEndpoint",
  );

  const page = at(source.navigationEndpoint, "browseEndpoint");
  const browseId = string(at(page, "browseId"));
  if (browseId) {
    switch (pageType(page)) {
      case "MUSIC_PAGE_TYPE_ALBUM": {
        const playlistId = string(
          at(play, "watchPlaylistEndpoint", "playlistId"),
        );
        return item({
          externalId: browseId,
          type: "album",
          title,
          // Without a link the artist follows the kind: "Single • Artist".
          artist: about.artist ?? about.rest[1] ?? null,
          artistId: about.artistId,
          artworkUrl,
          releaseDate: about.year,
          sourceUrl: playlistId ? playlistUrl(playlistId) : null,
        });
      }
      case "MUSIC_PAGE_TYPE_ARTIST":
        return item({
          externalId: browseId,
          type: "artist",
          title,
          artworkUrl,
          description: about.line,
        });
      case "MUSIC_PAGE_TYPE_PLAYLIST": {
        const playlistId = browseId.replace(/^VL/, "");
        return item({
          externalId: playlistId,
          type: "playlist",
          title,
          artist: about.line,
          artworkUrl,
          sourceUrl: playlistUrl(playlistId),
        });
      }
      default:
        return null;
    }
  }

  const watch =
    at(source.navigationEndpoint, "watchEndpoint") ??
    at(play, "watchEndpoint") ??
    find(titleText, "watchEndpoint");
  const videoId =
    string(at(row.playlistItemData, "videoId")) ?? string(at(watch, "videoId"));
  if (!videoId || !VIDEO_ID.test(videoId)) return null;
  if (find(watch, "musicVideoType") === "MUSIC_VIDEO_TYPE_PODCAST_EPISODE") {
    return null;
  }
  return item({
    externalId: videoId,
    type: "track",
    title,
    artist: about.artist ?? about.rest[0] ?? null,
    artistId: about.artistId,
    album: about.album,
    albumId: about.albumId,
    durationSec: about.durationSec,
    artworkUrl,
  });
}

/** Items once each; a page may list one twice. */
export function unique(items: (Item | null)[]): Item[] {
  const seen = new Set<string>();
  return items.filter((entry): entry is Item => {
    const key = `${entry?.type}:${entry?.externalId}`;
    if (!entry || seen.has(key)) return false;
    seen.add(key);
    return true;
  });
}

const link = (endpoint: unknown): Link | null => {
  const browseId = string(at(endpoint, "browseEndpoint", "browseId"));
  return browseId
    ? {
        browseId,
        params: string(at(endpoint, "browseEndpoint", "params")),
      }
    : null;
};

/** The shelves of a home, explore, charts or artist page, in order. */
export function parseShelves(page: Json): Shelf[] {
  const contents = [...findAll(page, "sectionListRenderer")]
    .concat([...findAll(page, "sectionListContinuation")])
    .flatMap((value) => list(at(value, "contents")));
  return contents.flatMap((entry) => {
    const carousel = at(entry, "musicCarouselShelfRenderer");
    const shelf = carousel ?? at(entry, "musicShelfRenderer");
    if (!shelf) return [];
    const header = at(shelf, "header", "musicCarouselShelfBasicHeaderRenderer");
    const heading = carousel ? at(header, "title") : at(shelf, "title");
    const title = text(heading);
    const raw = list(at(shelf, "contents"));
    const items = unique(raw.map(parseItem));
    if (!title || items.length === 0) return [];
    const ranked = raw.some((value) => find(value, "customIndexColumn"));
    const button = at(
      header,
      "moreContentButton",
      "buttonRenderer",
      "navigationEndpoint",
    );
    return [
      {
        title,
        subtitle: text(at(header, "strapline")),
        layout: ranked
          ? "chart"
          : items.every((value) => value.type === "track")
            ? "list"
            : "shelf",
        items,
        link:
          link(button) ??
          link(at(list(at(heading, "runs"))[0], "navigationEndpoint")) ??
          link(at(shelf, "bottomEndpoint")),
      },
    ];
  });
}

/** Every item of a page that is one long list or grid. */
export function parseList(page: Json): Item[] {
  const lists = [
    "gridRenderer",
    "musicPlaylistShelfRenderer",
    "musicShelfRenderer",
    "appendContinuationItemsAction",
  ].flatMap((name) => [...findAll(page, name)]);
  return unique(
    lists.flatMap((value) =>
      list(
        at(value, "items") ??
          at(value, "contents") ??
          at(value, "continuationItems"),
      ).map(parseItem),
    ),
  );
}

/** The token of the home page's next sections, or null. */
export function continuation(page: Json): string | null {
  return string(at(find(page, "nextContinuationData"), "continuation"));
}

/** Whether a playlist's page lists all its songs, not its first part. */
export function isWholeList(page: Json): boolean {
  const shelf = find(page, "musicPlaylistShelfRenderer");
  if (!shelf) return false;
  return (
    !find(shelf, "continuationItemRenderer") && !continuation(shelf as Json)
  );
}

export interface Header {
  title: string;
  artist: string | null;
  artistId: string | null;
  artworkUrl: string | null;
  year: string | null;
  description: string | null;
  /** The playlist that plays the page: an album's holds its audio tracks. */
  playlistId: string | null;
}

/** The top of an album, playlist or artist page; null without one. */
export function parseHeader(page: Json): Header | null {
  const album = find(page, "musicResponsiveHeaderRenderer");
  const header =
    album ??
    at(page, "header", "musicImmersiveHeaderRenderer") ??
    at(page, "header", "musicVisualHeaderRenderer");
  const title = text(at(header, "title"));
  if (!title) return null;
  const by = details([
    runs(at(header, "straplineTextOne")),
    runs(at(header, "subtitle")),
  ]);
  const strapline = text(at(header, "straplineTextOne"));
  const canonical = string(
    at(page, "microformat", "microformatDataRenderer", "urlCanonical"),
  );
  return {
    title,
    artist: album ? (by.artist ?? strapline) : null,
    artistId: album ? by.artistId : null,
    artworkUrl: artwork(at(header, "thumbnail")),
    year: by.year,
    description: text(
      find(at(header, "description"), "description") ??
        at(header, "description"),
    ),
    playlistId: canonical
      ? (/[?&]list=([\w-]+)/.exec(canonical)?.[1] ?? null)
      : null,
  };
}

/** The radio of an artist page, or null. */
export function artistRadio(page: Json): string | null {
  return string(
    at(
      page,
      "header",
      "musicImmersiveHeaderRenderer",
      "startRadioButton",
      "buttonRenderer",
      "navigationEndpoint",
      "watchEndpoint",
      "playlistId",
    ),
  );
}

export interface QueuePage {
  tracks: Item[];
  next: string | null;
}

/** The songs of a radio page or a `queue` answer. */
export function parseQueue(page: Json): QueuePage {
  // A song with a music video comes wrapped, its video as `counterpart`.
  const songs = [...findAll(withoutCounterparts(page), QUEUE_ITEM)];
  const tracks = songs.map((song) => {
    const videoId = string(at(song, "videoId"));
    const title = text(at(song, "title"));
    if (!videoId || !title || !VIDEO_ID.test(videoId)) return null;
    const about = details([runs(at(song, "longBylineText"))]);
    return item({
      externalId: videoId,
      type: "track",
      title,
      artist: about.artist ?? about.rest[0] ?? null,
      artistId: about.artistId,
      album: about.album,
      albumId: about.albumId,
      durationSec: seconds(text(at(song, "lengthText"))),
      artworkUrl: artwork(at(song, "thumbnail")),
    });
  });
  return {
    tracks: unique(tracks),
    next: string(at(find(page, "nextRadioContinuationData"), "continuation")),
  };
}

const QUEUE_ITEM = "playlistPanelVideoRenderer";

function withoutCounterparts(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(withoutCounterparts);
  if (!value || typeof value !== "object") return value;
  return Object.fromEntries(
    Object.entries(value)
      .filter(([key]) => key !== "counterpart")
      .map(([key, entry]) => [key, withoutCounterparts(entry)]),
  );
}
