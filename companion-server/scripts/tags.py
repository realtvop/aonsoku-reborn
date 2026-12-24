#!/usr/bin/env python3
"""Audio tag helper for the Aonsoku Companion Server (mutagen).

Usage (always one JSON object on stdout):
  tags.py read <file>
  tags.py write <file>            # JSON payload on stdin
  tags.py extract-cover <file> <out-without-extension>
  tags.py set-cover <file> <image>

`write` payload: {"tags": {title, artist, album, albumArtist, trackNumber,
discNumber, year, genre}, "lyrics": str|null, "replaygain": {...}|null,
"origin": {"source": str|null, "isrc": str|null}}.
Keys that are absent are left unchanged; null removes the tag. A track or
disc number keeps the file's total, and a year keeps the file's full date in
that year. A sort tag equal to the old value follows the new one, and a
multi-value artist list the new artist no longer names is removed, so a
rename leaves no stale copy of the old name behind. `origin` says where a
download came from: `source` goes into AONSOKU_SOURCE, and `isrc` into the
format's ISRC tag unless the file has one.
"""

import base64
import json
import re
import sys

try:
    import mutagen
    from mutagen.flac import FLAC, Picture
    from mutagen.id3 import APIC, ID3, TSRC, TXXX, USLT
    from mutagen.mp3 import MP3
    from mutagen.mp4 import MP4, MP4Cover, MP4FreeForm
    from mutagen.oggopus import OggOpus
    from mutagen.oggvorbis import OggVorbis
except ImportError:  # pragma: no cover - reported to the server
    print(json.dumps({"ok": False, "error": "mutagen is not installed"}))
    sys.exit(3)

EASY_KEYS = {
    "title": "title",
    "artist": "artist",
    "album": "album",
    "albumArtist": "albumartist",
    "genre": "genre",
    "year": "date",
    "trackNumber": "tracknumber",
    "discNumber": "discnumber",
}

CODECS = {
    "MP3": "mp3",
    "FLAC": "flac",
    "OggOpus": "opus",
    "OggVorbis": "vorbis",
    "WAVE": "pcm",
    "AIFF": "pcm",
    "WavPack": "wavpack",
    "MonkeysAudio": "ape",
    "DSF": "dsd",
}


def fail(message, code=1):
    print(json.dumps({"ok": False, "error": message}))
    sys.exit(code)


def first(value):
    if isinstance(value, list):
        return value[0] if value else None
    return value


def parse_int(value):
    if value is None:
        return None
    text = str(value).split("/")[0].strip()
    digits = "".join(ch for ch in text[:4] if ch.isdigit())
    return int(digits) if digits else None


def codec_of(audio):
    name = type(audio).__name__
    if name == "MP4":
        codec = getattr(audio.info, "codec", "") or ""
        if codec.startswith("alac"):
            return "alac"
        if codec.startswith("mp4a"):
            return "aac"
        return codec or "mp4"
    return CODECS.get(name, name.lower())


def read_lyrics(audio):
    tags = audio.tags
    if tags is None:
        return None
    if isinstance(tags, ID3):
        frames = tags.getall("USLT")
        return frames[0].text if frames else None
    if isinstance(audio, MP4):
        return first(tags.get("\xa9lyr"))
    for key in ("lyrics", "LYRICS", "unsyncedlyrics", "UNSYNCEDLYRICS"):
        if key in tags:
            return first(tags[key])
    return None


def has_cover(audio):
    tags = audio.tags
    if isinstance(audio, FLAC):
        return bool(audio.pictures)
    if tags is None:
        return False
    if isinstance(tags, ID3):
        return bool(tags.getall("APIC"))
    if isinstance(audio, MP4):
        return bool(tags.get("covr"))
    return "metadata_block_picture" in tags


def cmd_read(path):
    audio = mutagen.File(path)
    if audio is None:
        fail("unsupported file", 2)
    easy = mutagen.File(path, easy=True)
    tags = {}
    if easy is not None and easy.tags is not None:
        for key, easy_key in EASY_KEYS.items():
            try:
                value = first(easy.tags.get(easy_key))
            except Exception:
                value = None
            if key in ("trackNumber", "discNumber", "year"):
                value = parse_int(value)
            tags[key] = value
    info = audio.info
    bitrate = getattr(info, "bitrate", 0) or 0
    print(
        json.dumps(
            {
                "ok": True,
                "info": {
                    "durationSec": round(getattr(info, "length", 0) or 0, 3),
                    "bitrateKbps": round(bitrate / 1000) if bitrate else None,
                    "sampleRateHz": getattr(info, "sample_rate", None),
                    "channels": getattr(info, "channels", None),
                    "bitsPerSample": getattr(info, "bits_per_sample", None),
                    "codec": codec_of(audio),
                    "mimeType": audio.mime[0] if audio.mime else None,
                },
                "tags": tags,
                "lyrics": read_lyrics(audio),
                "hasCover": has_cover(audio),
            }
        )
    )


def write_lyrics(audio, lyrics):
    if isinstance(audio.tags, ID3) or isinstance(audio, MP3):
        if audio.tags is None:
            audio.add_tags()
        audio.tags.delall("USLT")
        if lyrics:
            audio.tags.add(USLT(encoding=3, lang="und", desc="", text=lyrics))
    elif isinstance(audio, MP4):
        if audio.tags is None:
            audio.add_tags()
        if lyrics:
            audio.tags["\xa9lyr"] = [lyrics]
        elif "\xa9lyr" in audio.tags:
            del audio.tags["\xa9lyr"]
    else:
        if audio.tags is None:
            audio.add_tags()
        if lyrics:
            audio.tags["LYRICS"] = [lyrics]
        else:
            for key in ("LYRICS", "lyrics"):
                if key in audio.tags:
                    del audio.tags[key]


def write_replaygain(audio, values):
    for key, value in values.items():
        name = "replaygain_" + key
        text = None if value is None else str(value)
        if isinstance(audio.tags, ID3) or isinstance(audio, MP3):
            if audio.tags is None:
                audio.add_tags()
            audio.tags.delall("TXXX:" + name.upper())
            if text is not None:
                audio.tags.add(TXXX(encoding=3, desc=name.upper(), text=[text]))
        elif isinstance(audio, MP4):
            if audio.tags is None:
                audio.add_tags()
            atom = "----:com.apple.iTunes:" + name
            if text is None:
                audio.tags.pop(atom, None)
            else:
                audio.tags[atom] = [MP4FreeForm(text.encode("utf-8"))]
        else:
            if audio.tags is None:
                audio.add_tags()
            if text is None:
                if name.upper() in audio.tags:
                    del audio.tags[name.upper()]
            else:
                audio.tags[name.upper()] = [text]


# The sort tag that holds a sortable copy of each name.
SORT_KEYS = {
    "title": "titlesort",
    "artist": "artistsort",
    "album": "albumsort",
    "albumArtist": "albumartistsort",
}

# Multi-value artist lists (as Picard writes them) that repeat a name tag,
# and the single-value copy some downloaders keep as PERFORMER.
ARTIST_LISTS = {"artist": "ARTISTS", "albumArtist": "ALBUMARTISTS"}
ARTIST_COPIES = {"artist": "PERFORMER"}


NAME_JOINS = re.compile(r"\s*(?:&|,|;|/|\u3001|\bfeat\.?|\bft\.?)\s*", re.I)


def same_names(a, b):
    """Whether two names list the same people, however they are joined."""
    if a is None or b is None:
        return False
    if a == b:
        return True
    split = lambda text: {part for part in NAME_JOINS.split(text) if part}
    return split(a) == split(b)


def easy_value(tags, key):
    try:
        return first(tags.get(key))
    except Exception:
        return None


def easy_set(tags, key, value):
    try:
        if value is None or value == "":
            if key in tags:
                del tags[key]
        else:
            tags[key] = [str(value)]
    except Exception:
        pass  # a format without this key keeps what it has


def tag_text(key, value, old):
    """The text to write for key, keeping the old total or full date."""
    text = str(value)
    old = "" if old is None else str(old).strip()
    if key in ("trackNumber", "discNumber") and "/" in old:
        total = old.split("/", 1)[1].strip()
        if total and total != "0" and "/" not in text:
            return text + "/" + total
    if key == "year" and len(old) > len(text) and old.startswith(text):
        return old
    return text


def raw_list(audio, name):
    tags = audio.tags
    if tags is None:
        return None
    if isinstance(tags, ID3):
        frame = tags.get("TXXX:" + name)
        return list(frame.text) if frame else None
    if isinstance(audio, MP4):
        values = tags.get("----:com.apple.iTunes:" + name)
        return [bytes(v).decode("utf-8", "replace") for v in values] if values else None
    values = tags.get(name)
    return list(values) if values else None


def raw_set_list(audio, name, values):
    tags = audio.tags
    if isinstance(tags, ID3):
        tags.delall("TXXX:" + name)
        if values:
            tags.add(TXXX(encoding=3, desc=name, text=values))
    elif isinstance(audio, MP4):
        atom = "----:com.apple.iTunes:" + name
        tags.pop(atom, None)
        if values:
            tags[atom] = [MP4FreeForm(v.encode("utf-8")) for v in values]
    else:
        if name in tags:
            del tags[name]  # Vorbis comments have no pop(key, default)
        if values:
            tags[name] = values


def write_origin(audio, origin):
    """Writes where a download came from; False when nothing changed."""
    changed = False
    source = origin.get("source")
    if source and raw_list(audio, "AONSOKU_SOURCE") != [source]:
        raw_set_list(audio, "AONSOKU_SOURCE", [source])
        changed = True
    isrc = origin.get("isrc")
    if isrc and isinstance(audio.tags, ID3):
        if not audio.tags.getall("TSRC"):
            audio.tags.add(TSRC(encoding=3, text=[isrc]))
            changed = True
    elif isrc and not raw_list(audio, "ISRC"):
        raw_set_list(audio, "ISRC", [isrc])
        changed = True
    return changed


def follow_renames(audio, renamed):
    """Brings artist lists and copies in line with renamed artists."""
    changed = False
    for key, (old, new) in renamed.items():
        name = ARTIST_LISTS.get(key)
        listed = raw_list(audio, name) if name else None
        if listed and not all(item in (new or "") for item in listed):
            raw_set_list(audio, name, None)
            changed = True
        name = ARTIST_COPIES.get(key)
        copy = raw_list(audio, name) if name else None
        if copy and len(copy) == 1 and same_names(copy[0], old):
            raw_set_list(audio, name, [new] if new else None)
            changed = True
    return changed


def cmd_write(path):
    payload = json.load(sys.stdin)
    renamed = write_names(path, payload["tags"]) if payload.get("tags") else {}
    origin = payload.get("origin")

    needs_raw = "lyrics" in payload or payload.get("replaygain") or renamed or origin
    if needs_raw:
        audio = mutagen.File(path)
        if audio is None:
            fail("unsupported file", 2)
        if audio.tags is None:
            audio.add_tags()
        changed = follow_renames(audio, renamed)
        if "lyrics" in payload:
            write_lyrics(audio, payload.get("lyrics"))
            changed = True
        if payload.get("replaygain"):
            write_replaygain(audio, payload["replaygain"])
            changed = True
        if origin and write_origin(audio, origin):
            changed = True
        if changed:
            audio.save()
    print(json.dumps({"ok": True}))


def write_names(path, tags):
    """Writes the plain tags; returns the artists it renamed."""
    easy = mutagen.File(path, easy=True)
    if easy is None:
        fail("unsupported file", 2)
    if easy.tags is None:
        easy.add_tags()
    renamed = {}
    for key, value in tags.items():
        easy_key = EASY_KEYS.get(key)
        if easy_key is None:
            continue
        old = easy_value(easy.tags, easy_key)
        new = None if value is None or value == "" else tag_text(key, value, old)
        easy_set(easy.tags, easy_key, new)
        if new == old:
            continue
        sort_key = SORT_KEYS.get(key)
        if sort_key and old is not None:
            if same_names(easy_value(easy.tags, sort_key), old):
                easy_set(easy.tags, sort_key, new)
        if key in ARTIST_LISTS:
            renamed[key] = (old, new)
    easy.save()
    return renamed


def cover_bytes(audio):
    if isinstance(audio, FLAC):
        if audio.pictures:
            return audio.pictures[0].data, audio.pictures[0].mime
        return None, None
    tags = audio.tags
    if tags is None:
        return None, None
    if isinstance(tags, ID3):
        frames = tags.getall("APIC")
        if frames:
            return frames[0].data, frames[0].mime
        return None, None
    if isinstance(audio, MP4):
        covers = tags.get("covr")
        if covers:
            cover = covers[0]
            mime = "image/png" if cover.imageformat == MP4Cover.FORMAT_PNG else "image/jpeg"
            return bytes(cover), mime
        return None, None
    blocks = tags.get("metadata_block_picture")
    if blocks:
        picture = Picture(base64.b64decode(blocks[0]))
        return picture.data, picture.mime
    return None, None


def cmd_extract_cover(path, out_base):
    audio = mutagen.File(path)
    if audio is None:
        fail("unsupported file", 2)
    data, mime = cover_bytes(audio)
    if not data:
        print(json.dumps({"ok": True, "path": None}))
        return
    ext = ".png" if mime == "image/png" else ".jpg"
    with open(out_base + ext, "wb") as handle:
        handle.write(data)
    print(json.dumps({"ok": True, "path": out_base + ext, "mimeType": mime or "image/jpeg"}))


def cmd_set_cover(path, image):
    with open(image, "rb") as handle:
        data = handle.read()
    mime = "image/png" if data[:8] == b"\x89PNG\r\n\x1a\n" else "image/jpeg"
    audio = mutagen.File(path)
    if audio is None:
        fail("unsupported file", 2)
    if isinstance(audio, FLAC):
        picture = Picture()
        picture.type = 3
        picture.mime = mime
        picture.data = data
        audio.clear_pictures()
        audio.add_picture(picture)
    elif isinstance(audio, MP4):
        if audio.tags is None:
            audio.add_tags()
        fmt = MP4Cover.FORMAT_PNG if mime == "image/png" else MP4Cover.FORMAT_JPEG
        audio.tags["covr"] = [MP4Cover(data, imageformat=fmt)]
    elif isinstance(audio, (OggOpus, OggVorbis)):
        picture = Picture()
        picture.type = 3
        picture.mime = mime
        picture.data = data
        audio.tags["metadata_block_picture"] = [
            base64.b64encode(picture.write()).decode("ascii")
        ]
    else:
        if audio.tags is None:
            audio.add_tags()
        audio.tags.delall("APIC")
        audio.tags.add(APIC(encoding=3, mime=mime, type=3, desc="Cover", data=data))
    audio.save()
    print(json.dumps({"ok": True}))


def main(argv):
    if len(argv) < 3:
        fail("usage: tags.py <read|write|extract-cover|set-cover> <file> ...", 64)
    command, path = argv[1], argv[2]
    try:
        if command == "read":
            cmd_read(path)
        elif command == "write":
            cmd_write(path)
        elif command == "extract-cover" and len(argv) == 4:
            cmd_extract_cover(path, argv[3])
        elif command == "set-cover" and len(argv) == 4:
            cmd_set_cover(path, argv[3])
        else:
            fail("unknown command", 64)
    except SystemExit:
        raise
    except Exception as error:  # report every mutagen failure as JSON
        fail("%s: %s" % (type(error).__name__, error))


if __name__ == "__main__":
    main(sys.argv)
