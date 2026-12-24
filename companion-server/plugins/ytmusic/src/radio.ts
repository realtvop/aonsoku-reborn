/**
 * Radios as the server's stations. YouTube Music sends about fifty songs at
 * a time and repeats many of them, while the server asks for a few and
 * leaves out what it played, so the songs it has not taken yet wait here.
 */
import type { Item, QueuePage } from "./parse";

/** Pages fetched for one call before giving up on finding new songs. */
const MAX_PAGES = 4;
const MAX_RADIOS = 100;
/** Songs answered beyond the asked count, for those the server leaves out. */
const SPARE = 20;

export interface RadioSource {
  /** The first songs of a station. */
  start(stationId: string, signal: AbortSignal): Promise<QueuePage>;
  /** The next songs, by the token of the page before. */
  more(token: string, signal: AbortSignal): Promise<QueuePage>;
  /** A radio of the song itself, when a station has no more songs. */
  songRadio(videoId: string, signal: AbortSignal): Promise<QueuePage>;
}

interface Radio {
  waiting: Item[];
  /** Songs the server took or left out; later pages repeat them. */
  decided: Set<string>;
  next: string | null;
  /** The ids of the last answer, in order, and how many were asked for. */
  offered: string[];
  asked: number;
}

export interface NextRequest {
  stationId: string;
  session: string | null;
  /** Ids the server played or took, oldest first. */
  history: string[];
  limit: number;
  signal: AbortSignal;
}

export class Radios {
  #radios = new Map<string, Radio>();
  constructor(private readonly source: RadioSource) {}

  async next(request: NextRequest) {
    const { stationId, history, limit, signal } = request;
    const known = request.session ? this.#radios.get(request.session) : null;
    const session = known ? (request.session as string) : crypto.randomUUID();
    const radio: Radio = known ?? {
      waiting: [],
      decided: new Set(),
      next: null,
      offered: [],
      asked: 0,
    };
    const seen = new Set(history);
    if (known) drop(radio, seen);
    const take = (page: QueuePage) => {
      const ids = new Set(radio.waiting.map((track) => track.externalId));
      const fresh = page.tracks.filter(
        ({ externalId: id }) =>
          !seen.has(id) && !ids.has(id) && !radio.decided.has(id),
      );
      radio.waiting.push(...fresh);
      radio.next = page.next;
      return fresh.length;
    };

    if (!known) take(await this.source.start(stationId, signal));
    for (
      let page = 0;
      radio.waiting.length < limit && page < MAX_PAGES;
      page++
    ) {
      const last = history.at(-1);
      if (radio.next) take(await this.source.more(radio.next, signal));
      else if (!last || take(await this.source.songRadio(last, signal)) === 0)
        break;
    }

    const tracks = radio.waiting.slice(0, limit + SPARE);
    radio.offered = tracks.map((track) => track.externalId);
    radio.asked = limit;
    this.#radios.delete(session);
    this.#radios.set(session, radio);
    if (this.#radios.size > MAX_RADIOS) {
      const oldest = this.#radios.keys().next().value;
      if (oldest) this.#radios.delete(oldest);
    }
    return { tracks, session };
  }
}

/**
 * Drops what the server has decided on: it reads an answer in order until
 * it has enough, so everything up to the last song it took, or the whole
 * answer when it took fewer than it asked for.
 */
function drop(radio: Radio, seen: Set<string>) {
  const taken = radio.offered.filter((id) => seen.has(id)).length;
  const last = radio.offered.findLastIndex((id) => seen.has(id));
  const decided =
    taken < radio.asked ? radio.offered : radio.offered.slice(0, last + 1);
  for (const id of decided) radio.decided.add(id);
  radio.waiting = radio.waiting.filter(
    ({ externalId: id }) => !radio.decided.has(id) && !seen.has(id),
  );
}
