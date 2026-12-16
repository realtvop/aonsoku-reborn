import {
  kanjiReadings,
  pinyinFirst,
  pinyinOthers,
  pinyinSyllables,
} from "./reading-data.ts";

/**
 * What a text can be typed as in Latin letters. Each syllable starts with a
 * capital, so a search can begin at a syllable but not inside one; "|"
 * separates alternatives and parts that are not adjacent.
 */
export interface SearchKeys {
  readonly pinyin: string;
  readonly romaji: string;
}

const FIRST_HAN = 0x4e00;
// Enough of the neighborhood of an alternative reading to type a phrase.
const PINYIN_WINDOW = 7;
const ROMAJI_WINDOW = 4;
const MAX_ROMAJI = 1500;
const MAX_RUN_OPTIONS = 40;
const BREAK = "|";

const han = /[㐀-鿿]/;
const kana = /[ぁ-ゖー]/;
const alphanumeric = /[\p{L}\p{N}]/u;

/** Whether a text has characters that pinyin or romaji can stand for. */
export function isTransliterable(text: string): boolean {
  return /[぀-ヿ㐀-鿿ｦ-ﾝ]/.test(text);
}

// Words not read as the sum of their characters, or often enough in titles.
const words = new Map(
  (
    "今日きょう 明日あした,あす 昨日きのう 大人おとな 一人ひとり 独りひとり " +
    "二人ふたり 今年ことし 今朝けさ 今夜こんや 一日いちにち,ついたち 時計とけい " +
    "部屋へや 笑顔えがお 息吹いぶき 日和ひより 吹雪ふぶき 梅雨つゆ 紅葉もみじ " +
    "田舎いなか 貴方あなた 彼方かなた 何処どこ 此処ここ 煙草たばこ 浴衣ゆかた " +
    "五月雨さみだれ 時雨しぐれ 向日葵ひまわり 紫陽花あじさい 大阪おおさか " +
    "日本にほん,にっぽん 七夕たなばた 行方ゆくえ 眼鏡めがね 黄昏たそがれ " +
    "陽炎かげろう 永遠えいえん,とわ 運命うんめい,さだめ 宇宙うちゅう,そら " +
    "果物くだもの 玩具おもちゃ 心地ここち 素人しろうと 上手じょうず 下手へた " +
    "友達ともだち 迷子まいご 風邪かぜ 土産みやげ 真似まね 叔父おじ 二十歳はたち " +
    "蒲公英たんぽぽ 秋桜こすもす,あきざくら 百合ゆり 薔薇ばら 蜻蛉とんぼ " +
    "東雲しののめ 十六夜いざよい 流石さすが 欠片かけら 海月くらげ 神楽かぐら " +
    "三日月みかづき 打上うちあげ 紅蓮ぐれん 紅蓮華ぐれんげ 林檎りんご 一番いちばん " +
    "米津よねづ 椎名しいな 初音はつね 宇多田うただ 中島なかじま 星野ほしの"
  )
    .split(" ")
    .map((entry) => {
      const start = entry.search(/[ぁ-ゖ]/);
      return [entry.slice(0, start), entry.slice(start).split(",")] as const;
    }),
);
const longestWord = Math.max(...[...words.keys()].map((word) => word.length));

const kanaRomaji = new Map<string, string>();
for (const [consonant, row] of [
  ["", "あいうえお"],
  ["k", "かきくけこ"],
  ["g", "がぎぐげご"],
  ["s", "さしすせそ"],
  ["z", "ざじずぜぞ"],
  ["t", "たちつてと"],
  ["d", "だ  でど"],
  ["n", "なにぬねの"],
  ["h", "はひふへほ"],
  ["b", "ばびぶべぼ"],
  ["p", "ぱぴぷぺぽ"],
  ["m", "まみむめも"],
  ["y", "や ゆ よ"],
  ["r", "らりるれろ"],
  ["w", "わ    "],
  ["", "ぁぃぅぇぉ"],
] as const)
  [...row].forEach((letter, i) => {
    if (letter !== " ") kanaRomaji.set(letter, consonant + "aiueo"[i]);
  });
for (const [letter, romaji] of Object.entries({
  ぢ: "zi",
  づ: "zu",
  ゐ: "i",
  ゑ: "e",
  を: "o",
  ん: "n",
  ゔ: "vu",
  ゎ: "wa",
  ゕ: "ka",
  ゖ: "ga",
  ゃ: "ya",
  ゅ: "yu",
  ょ: "yo",
}))
  kanaRomaji.set(letter, romaji);

// Small vowels that change the consonant; others only replace the vowel.
const smallVowelConsonants: Record<string, string> = {
  う: "w",
  し: "sy",
  ち: "ty",
  じ: "zy",
  ふ: "f",
  つ: "ts",
  い: "y",
};

interface Readings {
  readonly on: readonly string[];
  readonly kun: readonly string[];
}
let readings: ReadonlyMap<string, Readings> | undefined;
let polyphones: ReadonlyMap<string, readonly string[]> | undefined;
let syllables: readonly string[] | undefined;

function toHiragana(text: string): string {
  return text.replace(/[ァ-ヶ]/g, (letter) =>
    String.fromCharCode(letter.charCodeAt(0) - 0x60),
  );
}

function japaneseReadings(character: string): Readings | undefined {
  readings ??= new Map(
    kanjiReadings.split(" ").map((entry) => {
      const all = entry.slice(1).split(",");
      const isOn = (reading: string) => /[ァ-ヶ]/.test(reading);
      return [
        entry[0],
        {
          on: all.filter(isOn).map(toHiragana),
          kun: all.filter((reading) => !isOn(reading)),
        },
      ];
    }),
  );
  return readings.get(character);
}

function pinyinReadings(character: string): readonly string[] {
  const position = (character.charCodeAt(0) - FIRST_HAN) * 2;
  const index = pinyinFirst.slice(position, position + 2);
  if (position < 0 || !index || index === "--") return [];
  syllables ??= pinyinSyllables.split(" ");
  polyphones ??= new Map(
    pinyinOthers
      .split(" ")
      .map((entry) => [entry[0], entry.slice(1).split(",")]),
  );
  return [
    syllables[Number.parseInt(index, 36)],
    ...(polyphones.get(character) ?? []),
  ];
}

function capitalized(syllable: string): string {
  return syllable && syllable[0].toUpperCase() + syllable.slice(1);
}

function pinyinKeys(text: string): string {
  // One entry per character; a break where other letters interrupt.
  const units: (readonly string[])[] = [];
  for (const character of text) {
    const options = han.test(character) ? pinyinReadings(character) : [];
    if (options.length) units.push(options.map(capitalized));
    else if (
      alphanumeric.test(character) &&
      units.length &&
      units[units.length - 1][0] !== BREAK
    )
      units.push([BREAK]);
  }
  if (!units.some(([first]) => first !== BREAK)) return "";

  const keys = new Set<string>();
  const add = (map: (syllable: string) => string) => {
    const base = units.map(([first]) => map(first));
    keys.add(base.join(""));
    units.forEach((options, i) => {
      for (const option of options.slice(1)) {
        const other = map(option);
        if (other === base[i]) continue;
        keys.add(
          base.slice(Math.max(0, i - PINYIN_WINDOW), i).join("") +
            other +
            base.slice(i + 1, i + 1 + PINYIN_WINDOW).join(""),
        );
      }
    });
  };
  add((syllable) => syllable);
  add((syllable) => syllable[0]);
  return [...keys]
    .join(BREAK)
    .replace(/\|{2,}|\|$/g, (run) => (run.length > 1 ? BREAK : ""));
}

/** Writes kana in Latin letters; `starts` are the places a search can begin. */
function romanize(text: string, starts: ReadonlySet<number> | null): string {
  let result = "";
  let doubled = false;
  let begins = false;
  for (let i = 0; i < text.length; i++) {
    begins ||= starts === null || starts.has(i);
    const letter = text[i];
    if (letter === "っ") {
      doubled = true;
      continue;
    }
    let romaji = kanaRomaji.get(letter);
    if (romaji === undefined) continue;
    const next = text[i + 1] ?? "";
    if ("ゃゅょ".includes(next) && next) {
      romaji = romaji.slice(0, -1) + kanaRomaji.get(next);
      i++;
    } else if ("ぁぃぅぇぉ".includes(next) && next) {
      const vowel = kanaRomaji.get(next) ?? "";
      const consonant = smallVowelConsonants[letter] ?? romaji.slice(0, -1);
      // "wo" and "du" are written as を and づ are.
      romaji =
        consonant === "w" && vowel === "o"
          ? "o"
          : consonant === "d" && vowel === "u"
            ? "zu"
            : consonant + vowel;
      i++;
    }
    if (doubled && /^[^aiueon]/.test(romaji)) romaji = romaji[0] + romaji;
    doubled = false;
    result += begins ? capitalized(romaji) : romaji;
    begins = false;
  }
  return result;
}

/** Drops the second half of long vowels, however they are typed. */
function shortVowels(romaji: string): string {
  let result = "";
  for (const letter of romaji) {
    const vowel = letter.toLowerCase();
    const previous = result[result.length - 1]?.toLowerCase();
    if (
      "aiueo".includes(vowel) &&
      (previous === vowel || (previous === "o" && vowel === "u"))
    )
      continue;
    result += letter;
  }
  return result;
}

const inflected = /[うくぐすつぬぶむるい]$/;

/** The part of a native reading a character itself stands for before kana. */
function kunForms(
  kun: readonly string[],
  following: string,
  compound = false,
): string[] {
  const forms = kun.flatMap((reading) => {
    let stem = 0;
    let longest = 0;
    for (let i = 1; i < reading.length; i++) {
      let shared = 0;
      while (
        i + shared < reading.length &&
        reading[i + shared] === following[shared]
      )
        shared++;
      if (shared > longest) {
        stem = i;
        longest = shared;
      }
    }
    if (stem) return [reading.slice(0, stem)];
    // 花やか and 三っつ always show these endings.
    if (/(?:[やら]か|っつ)$/.test(reading)) return [];
    const shortest = following ? 2 : 3;
    if (reading.length < shortest || !inflected.test(reading)) return [reading];
    const inflectedStem = reading.slice(0, -1);
    // 歌声 takes うた, not うたう.
    return compound && kun.length > 1
      ? [inflectedStem]
      : [reading, inflectedStem];
  });
  return [...new Set(forms)].filter((form) => !form.endsWith("っ"));
}

const voiced: Record<string, string> = {};
for (const [plain, changed] of [
  ["かきくけこさしすせそたちつてと", "がぎぐげござじずぜぞだぢづでど"],
  ["はひふへほ", "ばびぶべぼ"],
])
  [...plain].forEach((letter, i) => {
    voiced[letter] = changed[i];
  });
const semivoiced: Record<string, string> = {};
[..."はひふへほ"].forEach((letter, i) => {
  semivoiced[letter] = "ぱぴぷぺぽ"[i];
});

function withFirst(reading: string, map: Record<string, string>) {
  const first = map[reading[0]];
  return first && first + reading.slice(1);
}

/** A later part of a compound often starts voiced: 花火 is はなび. */
function withVoiced(reading: string): string[] {
  const changed = withFirst(reading, voiced);
  return changed ? [reading, changed] : [reading];
}

/** 学 + 校 is がっこう, 三 + 本 is さんぼん. */
function joinedOn(left: string, right: string): (readonly string[])[] {
  const joined: (readonly string[])[] = [[left, right]];
  const last = left[left.length - 1];
  const next = right[0];
  const doubles =
    left.length > 1 &&
    (((last === "つ" || last === "ち") &&
      /[かきくけこさしすせそたちつてとはひふへほ]/.test(next)) ||
      ((last === "く" || last === "き") && /[かきくけこ]/.test(next)));
  if (doubles)
    joined.unshift([
      `${left.slice(0, -1)}っ`,
      withFirst(right, semivoiced) ?? right,
    ]);
  if (last === "ん")
    for (const map of [semivoiced, voiced]) {
      const changed = withFirst(right, map);
      if (changed) joined.push([left, changed]);
    }
  return joined;
}

function product(
  left: readonly string[],
  right: readonly string[],
  join: (a: string, b: string) => (readonly string[])[] = (a, b) => [[a, b]],
) {
  return left.flatMap((a) => right.flatMap((b) => join(a, b)));
}

/** Readings of two adjacent characters, the likeliest first. */
function pairOptions(
  first: Readings,
  second: Readings,
  following: string,
): (readonly string[])[] {
  const firstKun = kunForms(first.kun, "", true);
  const secondKun = kunForms(second.kun, following, true);
  return [
    ...product(first.on, second.on, joinedOn),
    ...product(firstKun, secondKun.flatMap(withVoiced)),
    ...product(first.on.slice(0, 1), secondKun.flatMap(withVoiced)),
    ...product(firstKun, second.on.slice(0, 1).flatMap(withVoiced)),
  ].slice(0, MAX_RUN_OPTIONS);
}

function romanizedChunks(chunks: readonly string[]): string {
  const starts = new Set<number>();
  let length = 0;
  for (const chunk of chunks) {
    starts.add(length);
    length += chunk.length;
  }
  return romanize(chunks.join(""), starts);
}

interface Unit {
  readonly options: readonly string[];
  /** The same kana with the particles は and へ as they are said. */
  readonly spoken?: string;
}

function uniqueOptions(chunks: readonly (readonly string[])[]): string[] {
  return [...new Set(chunks.map(romanizedChunks))].filter(Boolean);
}

/** A run of kanji without a word of its own, before `following` kana. */
function kanjiUnit(
  run: readonly string[],
  following: string,
  fragments: Set<string>,
): Unit {
  const each = run.map(
    (character) => japaneseReadings(character) ?? { on: [], kun: [] },
  );
  if (each.length === 1)
    return {
      options: uniqueOptions(
        [...kunForms(each[0].kun, following), ...each[0].on].map((reading) => [
          reading,
        ]),
      ),
    };
  if (each.length === 2)
    return {
      options: uniqueOptions(pairOptions(each[0], each[1], following)),
    };

  const nextTo = (i: number) => (i === each.length - 1 ? following : "");
  for (let i = 0; i + 1 < each.length; i++)
    for (const option of uniqueOptions(
      pairOptions(each[i], each[i + 1], nextTo(i + 1)),
    ))
      fragments.add(option);
  const likely = each.map(({ on, kun }, i) => {
    const native = kunForms(kun, nextTo(i), true).slice(0, 1);
    const main = [...on.slice(0, 1), ...native];
    return {
      main: i === 0 ? main : main.flatMap(withVoiced),
      others: on.slice(1),
    };
  });
  const usual = likely.map(({ main }) => main[0] ?? "");
  const combined: (readonly string[])[] =
    each.length === 3
      ? likely.reduce<(readonly string[])[]>(
          (runs, { main }) =>
            main.length
              ? runs.flatMap((run) => main.map((reading) => [...run, reading]))
              : runs,
          [[]],
        )
      : [
          usual,
          // Longer names change one character at a time.
          ...likely.flatMap(({ main, others }, i) =>
            [...main.slice(1), ...others].map((reading) =>
              usual.map((other, at) => (at === i ? reading : other)),
            ),
          ),
        ];
  return { options: uniqueOptions(combined) };
}

function romajiKeys(text: string): string {
  const characters = [...toHiragana(text)];
  const isKana = (character: string | undefined) =>
    character !== undefined && kana.test(character);
  // Without kana, a character Japanese does not use marks a Chinese text.
  if (
    !characters.some(isKana) &&
    characters.some(
      (character) => han.test(character) && !japaneseReadings(character),
    )
  )
    return "";

  const units: Unit[] = [];
  const fragments = new Set<string>();
  const kanaFrom = (start: number) => {
    let end = start;
    while (isKana(characters[end])) end++;
    return characters.slice(start, end).join("");
  };
  for (let i = 0; i < characters.length; ) {
    const character = characters[i];
    if (isKana(character)) {
      const run = kanaFrom(i);
      const spoken = run.replace(/[はへ]/g, (letter, position: number) =>
        position === 0 && units.length === 0
          ? letter
          : letter === "は"
            ? "わ"
            : "え",
      );
      units.push({
        options: [romanize(run, null)],
        spoken: spoken === run ? undefined : romanize(spoken, null),
      });
      i += run.length;
    } else if (japaneseReadings(character)) {
      const wordAt = (start: number) => {
        for (let length = longestWord; length > 1; length--) {
          const word = characters.slice(start, start + length).join("");
          if (words.has(word)) return word;
        }
        return undefined;
      };
      const word = wordAt(i);
      let end = i + (word?.length ?? 1);
      if (!word)
        while (
          end < characters.length &&
          japaneseReadings(characters[end]) &&
          !wordAt(end)
        )
          end++;
      const unit = kanjiUnit(
        characters.slice(i, end),
        kanaFrom(end),
        fragments,
      );
      units.push(
        word
          ? {
              options: [
                ...new Set([
                  ...uniqueOptions(
                    (words.get(word) ?? []).map((reading) => [reading]),
                  ),
                  ...unit.options,
                ]),
              ],
            }
          : unit,
      );
      i = end;
    } else {
      if (alphanumeric.test(character) && units.length)
        units.push({ options: [BREAK] });
      i++;
    }
  }

  const keys = new Set<string>();
  let length = 0;
  const add = (romaji: string) => {
    const key = shortVowels(romaji);
    if (!/[a-z]/i.test(key) || keys.has(key)) return;
    if (length && length + key.length > MAX_ROMAJI) return;
    keys.add(key);
    length += key.length + 1;
  };
  const write = (start: number, end: number, at: number, option: string) => {
    const part = units.slice(start, end);
    const join = (useSpoken: boolean) =>
      part
        .map((unit, i) =>
          start + i === at
            ? option
            : ((useSpoken ? unit.spoken : undefined) ?? unit.options[0] ?? ""),
        )
        .join("");
    add(join(false));
    if (part.some(({ spoken }) => spoken)) add(join(true));
  };
  write(0, units.length, -1, "");
  units.forEach(({ options }, i) => {
    for (const option of options.slice(1))
      write(Math.max(0, i - ROMAJI_WINDOW), i + 1 + ROMAJI_WINDOW, i, option);
  });
  for (const fragment of fragments) add(fragment);
  return [...keys].join(BREAK);
}

/** The pinyin and romaji a text can be found by; empty for other scripts. */
export function searchKeys(text: string): SearchKeys {
  if (!isTransliterable(text)) return { pinyin: "", romaji: "" };
  const normalized = text.normalize("NFKC").replace(/([㐀-鿿])々/g, "$1$1");
  return { pinyin: pinyinKeys(normalized), romaji: romajiKeys(normalized) };
}

/** A typed word in the spelling of `SearchKeys`, or null if it cannot be one. */
export function latinQuery(token: string): SearchKeys | null {
  const letters = token
    .normalize("NFD")
    .replace(/[\p{M}'’-]/gu, "")
    .toLowerCase();
  if (!/^[a-z]{2,}$/.test(letters)) return null;
  const romaji = letters
    // The last syllable may still be incomplete.
    .replace(/(?:sh)$/, "s")
    .replace(/(?:ch|ts|c)$/, "t")
    .replace(/j$/, "z")
    .replace(/oh(?![aiueoy])/g, "o")
    .replace(/cch/g, "tch")
    .replace(/shi/g, "si")
    .replace(/sh/g, "sy")
    .replace(/chi/g, "ti")
    .replace(/ch/g, "ty")
    .replace(/tsu/g, "tu")
    .replace(/ji/g, "zi")
    .replace(/jy?/g, "zy")
    .replace(/fu/g, "hu")
    .replace(/dz?u/g, "zu")
    .replace(/wo/g, "o");
  return { pinyin: letters.replace(/v/g, "u"), romaji: shortVowels(romaji) };
}

function startsSyllable(keys: string, query: string): boolean {
  if (query.length < 2) return false;
  const lower = keys.toLowerCase();
  for (
    let at = lower.indexOf(query);
    at >= 0;
    at = lower.indexOf(query, at + 1)
  )
    if (keys[at] !== lower[at]) return true;
  return false;
}

export function matchesSearchKeys(
  keys: SearchKeys,
  query: SearchKeys,
): boolean {
  return (
    startsSyllable(keys.pinyin, query.pinyin) ||
    startsSyllable(keys.romaji, query.romaji)
  );
}

/** The SQLite GLOB pattern with the meaning of `matchesSearchKeys`. */
export function searchKeyPattern(query: string): string {
  if (query.length < 2) return "";
  return (
    "*" +
    query[0].toUpperCase() +
    [...query.slice(1)]
      .map((letter) => `[${letter}${letter.toUpperCase()}]`)
      .join("") +
    "*"
  );
}
