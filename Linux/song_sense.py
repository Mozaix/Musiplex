"""What a song is, for the mixes (4.1.1): the same rules as the Mac and iPhone apps
(Shared/Recommender.swift, Shared/Mixes.swift and Mac/GenreLookup.swift; change them together).

- Copies and versions of a song count as one song.
- A song's genre is its own: from its file, from your Mac, or looked up once on Apple's free public music
  search when you turn that on (only song titles and artist names are sent, never what you play).
- A song is in one mix at most, and only in one it fits.
"""

from __future__ import annotations

import asyncio
import datetime
import hashlib
import json
import math
import random
import re
import time
import unicodedata
from functools import lru_cache
from pathlib import Path

# ---- names

_CUT = re.compile(r",(?! the )| & | x | feat\.? | ft\.? | with ")
_BRACKETS = re.compile(r"\s*[(\[【（][^)\]】）]*[)\]】）]")
_VERSION = re.compile(r"\s+-\s+[^-]*\b(slowed|sped|speed|reverb|remaster(ed)?|remix|version|edit|mix|live|acoustic|instrumental|bonus)\b.*$", re.I)
_FEAT = re.compile(r"\s+(feat|ft)\.?\s.*$", re.I)


@lru_cache(20000)
def norm(s: str) -> str:
    return "".join(c for c in unicodedata.normalize("NFKD", (s or "").casefold()) if c.isalnum())


@lru_cache(20000)
def primary(artist: str) -> str:
    """"Drake, 21 Savage" / "A & B" / "X feat. Y" → "drake" ("Tyler, The Creator" stays whole)."""
    low = (artist or "").lower()
    m = _CUT.search(low)
    return (low[:m.start()] if m else low).strip()


def bare(title: str) -> str:
    return _FEAT.sub("", _VERSION.sub("", _BRACKETS.sub("", title or "")))


@lru_cache(20000)
def base(title: str) -> str:
    return norm(bare(title)) or norm(title)


def key(t: dict) -> str:
    """The same for every copy and version of a song."""
    return base(t["title"]) + "|" + norm(primary(t["artist"]))


def _words(s: str) -> str:
    s = s.lower().replace("r&b", "rnb").replace("lo-fi", "lofi")
    return " " + "".join(c if c.isalnum() else " " for c in s) + " "


# ---- genres

FAMILIES = [
    ("K-Pop/J-Pop", ["k pop", "kpop", "j pop", "jpop", "c pop", "mandopop", "cantopop", "anime", "city pop"]),
    ("Reggae/Afro", ["reggae", "afro*", "dancehall", "amapiano", "ska", "dub"]),
    ("Latin", ["latin*", "reggaeton", "salsa", "bachata", "urbano", "brazilian", "bossa", "mpb", "sertanejo", "baile"]),
    ("Chill/Ambient", ["ambient", "downtempo", "lofi", "chill*", "easy listening", "new age", "relaxation", "meditation", "lullabies", "trip hop"]),
    ("Hip-Hop/Rap", ["hip hop", "hiphop", "rap", "trap", "drill", "grime", "rapper"]),
    ("R&B/Soul", ["rnb", "soul", "funk", "motown", "neo soul"]),
    ("Classical/Score", ["classic", "classical", "orchestr*", "piano", "soundtrack", "score", "instrumental", "video game", "game", "neo classical", "opera", "original score"]),
    ("Jazz/Blues", ["jazz", "blues", "swing", "bop"]),
    ("Rock", ["rock", "grunge", "punk", "metal", "metalcore", "hardcore", "emo", "shoegaze"]),
    ("Alternative/Indie", ["altern*", "indie", "psychedel*", "bedroom*", "dream pop"]),
    ("Electronic", ["electr*", "house", "techno", "edm", "dance", "dubstep", "drum*", "jungle", "breakbeat", "trance", "phonk", "synth*", "garage", "hyperpop"]),
    ("Country/Folk", ["country", "folk", "acoustic", "singer", "bluegrass", "americana"]),
    ("Arabic", ["arab*", "khaleeji", "shaabi", "levant", "egyptian", "maghreb"]),
    ("Pop", ["pop", "vocal"]),
]


@lru_cache(2000)
def family(raw: str | None) -> str | None:
    """Broad family for a genre, so "Trap", "Hip-Hop/Rap" and "Rap" count as one."""
    if not raw or not raw.strip():
        return None
    raw = raw.strip()
    w = _words(raw)
    if " trip hop " in w:
        return "Chill/Ambient"
    if " rock " in w:
        return "Alternative/Indie" if " indie " in w or " alternative " in w else "Rock"
    for name, words in FAMILIES:
        if any(" " + x[:-1] in w if x.endswith("*") else f" {x} " in w for x in words):
            return name
    return raw[:1].upper() + raw[1:]


def families(tracks: list[dict]) -> dict[str, str]:
    """Genre family for every song; songs without a genre borrow their artist's most common one."""
    out, by_artist = {}, {}
    for t in tracks:
        f = family(t.get("genre"))
        if f:
            out[t["id"]] = f
            c = by_artist.setdefault(primary(t["artist"]), {})
            c[f] = c.get(f, 0) + 1
    for t in tracks:
        c = by_artist.get(primary(t["artist"])) if t["id"] not in out else None
        if c:
            out[t["id"]] = min(c, key=lambda g: (-c[g], g))
    return out


# ---- one of each song

def _kbps(t: dict) -> int:
    return round((t.get("size") or 0) * 8 / t["duration"] / 1000) if t.get("duration") else 0


def songs(tracks: list[dict], stats: dict) -> list[dict]:
    """One of each song: the copy you play most, then the song itself before a version of it, then the best sounding."""
    best: dict[str, tuple] = {}
    for t in tracks:
        rank = (-stats.get(t["id"], {}).get("p", 0), len(t["title"]), -_kbps(t), t["id"])
        k = key(t)
        if k not in best or rank < best[k][0]:
            best[k] = (rank, t)
    return [t for _, t in best.values()]


def heard(tracks: list[dict], stats: dict) -> dict[str, dict]:
    """Plays, skips and when it was last heard, of all copies of each song together."""
    out: dict[str, dict] = {}
    for t in tracks:
        s = stats.get(t["id"])
        if s:
            o = out.setdefault(key(t), {"p": 0, "s": 0, "last": 0})
            o["p"] += s.get("p", 0)
            o["s"] += s.get("s", 0)
            o["last"] = max(o["last"], s.get("last", 0) or 0)
    return out


# ---- moods

CALM = ("slowed", "reverb", "acoustic", "piano", "lullaby", "lofi", "ambient", "stripped", "unplugged")
LOUD = ("sped up", "speed up", "nightcore", "hardstyle", "phonk", "hardcore", "workout", "club mix")
WORDLESS = ("instrumental", "piano", "lofi", "ost", "orchestral", "sonata", "nocturne", "suite", "theme")
CHILL_FITS = {"Chill/Ambient": 1, "R&B/Soul": 0.8, "Jazz/Blues": 0.9, "Country/Folk": 0.8, "Alternative/Indie": 0.6, "Classical/Score": 0.6,
              "Reggae/Afro": 0.5, "Pop": 0.4, "K-Pop/J-Pop": 0.4, "Arabic": 0.4, "Latin": 0.4, "Hip-Hop/Rap": 0.3, "Electronic": 0.3}
ENERGY_FITS = {"Electronic": 0.9, "Rock": 0.9, "Hip-Hop/Rap": 0.8, "Latin": 0.8, "K-Pop/J-Pop": 0.8, "Pop": 0.7, "Reggae/Afro": 0.7,
               "Alternative/Indie": 0.5, "Arabic": 0.5, "R&B/Soul": 0.4}
FOCUS_FITS = {"Chill/Ambient": 1, "Classical/Score": 1, "Jazz/Blues": 0.7}


class MoodSound:
    """How well a song suits Chill, Energy and Focus: how it sounds next to the rest of the library when that's been
    measured (your Mac does that), its genre, and words in its title. None: it doesn't."""

    def __init__(self, tracks: list[dict]):
        have = sorted((t["energy"], t["id"]) for t in tracks if isinstance(t.get("energy"), (int, float)))
        self.place = {i: n / (len(have) - 1) for n, (_, i) in enumerate(have)} if len(have) >= 20 and len(have) * 2 >= len(tracks) else {}

    @staticmethod
    def says(t: dict, words) -> bool:
        title = _words(t["title"])
        return any(f" {w} " in title for w in words)

    def chill(self, t, genre):
        if self.says(t, LOUD):
            return None
        calm, g, p = self.says(t, CALM), CHILL_FITS.get(genre, 0.1), self.place.get(t["id"])
        if p is not None:
            return g + 0.55 - p + (0.3 if calm else 0) if p <= (0.55 if calm else 0.4) else None
        return g + (0.3 if calm else 0) if g >= 0.8 or calm else None

    def energy(self, t, genre):
        g = 0.4 if genre is None else ENERGY_FITS.get(genre)
        if g is None or self.says(t, CALM):
            return None
        loud, p = self.says(t, LOUD), self.place.get(t["id"])
        if p is not None:
            return g + p - 0.5 + (0.3 if loud else 0) if p >= (0.5 if loud else 0.7) else None
        return g + (0.3 if loud else 0) if g >= 0.8 or loud else None

    def focus(self, t, genre):
        wordless, p = self.says(t, WORDLESS), self.place.get(t["id"])
        g = FOCUS_FITS.get(genre, 0.7 if wordless else None)
        if g is None or self.says(t, LOUD) or (p is not None and p > 0.75):
            return None
        return g + (0.3 if wordless else 0)


# ---- the mixes

def spread(scored: list[tuple[float, dict]], count: int, per_artist: int = 3) -> list[dict]:
    """The best `count`, at most `per_artist` of one artist, and no two of theirs in a row where that can be helped."""
    per, out = {}, []
    for _, t in sorted(scored, key=lambda x: (-x[0], x[1]["id"])):
        a = primary(t["artist"])
        if per.get(a, 0) >= per_artist:
            continue
        per[a] = per.get(a, 0) + 1
        out.append(t)
        if len(out) >= count:
            break
    for i in range(1, len(out)):
        if primary(out[i]["artist"]) == primary(out[i - 1]["artist"]):
            j = next((j for j in range(i + 1, len(out)) if primary(out[j]["artist"]) != primary(out[i]["artist"])), None)
            if j is not None:
                out[i], out[j] = out[j], out[i]
    return out


def mix_name(f: str) -> str:
    """"Hip-Hop/Rap" → "Hip-Hop Mix" """
    return {"Alternative/Indie": "Indie & Alternative", "Jazz/Blues": "Jazz & Blues", "Classical/Score": "Classical & Scores",
            "Country/Folk": "Country & Folk", "Reggae/Afro": "Reggae & Afro", "K-Pop/J-Pop": "K-Pop & J-Pop",
            "Chill/Ambient": "Ambient"}.get(f, f.split("/")[0]) + " Mix"


def mixes(tracks: list[dict], stats: dict, at: float | None = None) -> list[dict]:
    """Made for You, new every day (4.6: Discover too): [{"id", "name", "subtitle", "trackIDs"}].
    One that can't be filled with songs that fit isn't made."""
    at = at or time.time()
    one = songs(tracks, stats)
    if len(one) < 20:
        return []
    genre, played, sound = families(tracks), heard(tracks, stats), MoodSound(one)
    keys = {t["id"]: key(t) for t in one}
    plays = lambda t: played.get(keys[t["id"]], {}).get("p", 0)
    roomy = len(one) >= 150              # a small library can't fill seven mixes without sharing songs
    day, date = time.strftime("%Y%m%d", time.localtime(at)), datetime.date.fromtimestamp(at).toordinal()
    taken: set[str] = set()
    made: dict[str, dict] = {}

    def like(t):
        h = played.get(keys[t["id"]])
        return math.log1p(h["p"]) - 1.5 * h["s"] / (h["p"] + h["s"] + 1) if h else 0.0

    def fill(mid, name, line, count, score, least=10, chance=2.0):
        r = random.Random(f"{mid} {day}")
        scored = []
        for t in one:
            # Songs take turns, one day on and one day off, so tomorrow's mix isn't today's again (4.6).
            x = r.random() * chance + (1.8 if chance and (sum(t["id"].encode()) + date) % 2 else 0)
            s = score(t) if t["id"] not in taken else None
            if s is not None:
                scored.append((s + x, t))
        got = spread(scored, count)
        if len(got) < least:
            return
        if roomy:
            taken.update(t["id"] for t in got)
        if line is None:
            names = list(dict.fromkeys(t["artist"] for t in got if t["artist"]))[:2]
            line = ", ".join(names) + " and more" if names else "Made for you"
        made[mid] = {"id": mid, "name": name, "subtitle": "auto · " + line, "trackIDs": [t["id"] for t in got]}

    def forgotten(t):
        h = played.get(keys[t["id"]])
        return math.log1p(h["p"]) if h and h["p"] >= 3 and 0 < h["last"] < at - 45 * 86400 else None

    mood = lambda fit, w: lambda t: None if (x := fit(t, genre.get(t["id"]))) is None else x * 3 + max(like(t), 0) * w
    # The pickiest first, so they get the songs that fit them best.
    fill("auto-forgotten", "Forgotten Favorites", "You loved these. It's been a while", 30, forgotten, least=6, chance=1.6)
    fill("auto-mood-focus", "Focus", "Few words, steady flow", 30, mood(sound.focus, 0.5))
    fill("auto-mood-chill", "Chill", "Slow down", 30, mood(sound.chill, 0.8))
    fill("auto-mood-energy", "Energy", "Turn it up", 30, mood(sound.energy, 0.8))
    # One per genre you play most, called by its genre: favourites, with a few you rarely play.
    weight: dict[str, float] = {}
    for t in one:
        if (g := genre.get(t["id"])):
            h = played.get(keys[t["id"]], {})
            weight[g] = weight.get(g, 0) + 1 + 3 * h.get("p", 0) - h.get("s", 0)
    total = sum(max(v, 0) for v in weight.values()) or 1
    share = {g: max(v, 0) / total for g, v in weight.items()}
    n = 0
    for g in sorted(share, key=lambda g: (-share[g], g)):
        if n >= 3 or not share[g]:
            break
        fill(f"auto-mix-{n + 1}", mix_name(g), None, 25,
             lambda t: like(t) * 1.4 + (0 if plays(t) else 0.5) if genre.get(t["id"]) == g else None, chance=2.2)
        n += f"auto-mix-{n + 1}" in made
    # Songs you own and have never played (any copy). Each genre gets places by how much you like it, not by how
    # many songs it has, so it isn't all one genre.
    new = [t for t in one if keys[t["id"]] not in played]
    many: dict[str | None, int] = {}
    for t in new:
        many[genre.get(t["id"])] = many.get(genre.get(t["id"]), 0) + 1
    r = random.Random(f"auto-discover draw {day}")
    draw = {}
    for t in one:
        g, x = genre.get(t["id"]), 1 - r.random()
        if g in many:
            draw[t["id"]] = math.log(x) * many[g] / math.sqrt(max(share.get(g, 0), 0.002))
    fill("auto-discover", "Discover", "Songs you have but haven't played yet", 30,
         lambda t: draw.get(t["id"]) if keys[t["id"]] not in played else None, chance=0)
    order = ("auto-mix-1", "auto-mix-2", "auto-mix-3", "auto-discover", "auto-mood-chill", "auto-mood-energy", "auto-mood-focus", "auto-forgotten")
    return [made[i] for i in order if i in made]


def suggested(tracks: list[dict], stats: dict, count: int = 20, at: float | None = None) -> list[str]:
    """Home's "Suggested from your library" (4.6): songs you've never or hardly played that fit what you do play, other
    ones every day."""
    one = songs(tracks, stats)
    genre, played = families(tracks), heard(tracks, stats)
    weight: dict[str, float] = {}
    fans: dict[str, int] = {}
    for t in one:
        h = played.get(key(t), {})
        fans[primary(t["artist"])] = fans.get(primary(t["artist"]), 0) + h.get("p", 0)
        if (g := genre.get(t["id"])):
            weight[g] = weight.get(g, 0) + 1 + 3 * h.get("p", 0) - h.get("s", 0)
    total = sum(max(v, 0) for v in weight.values()) or 1
    top = {a for a in sorted(fans, key=lambda a: (-fans[a], a))[:15] if fans[a]}
    r = random.Random("suggested " + time.strftime("%Y%m%d", time.localtime(at or time.time())))
    scored = []
    for t in one:
        luck, h = r.random() * 1.5, played.get(key(t))
        if h and (h["p"] > 2 or h["s"] > h["p"]):
            continue
        fits = max(weight.get(genre.get(t["id"]), 0), 0) / total * 3 + (0.5 if primary(t["artist"]) in top else 0)
        scored.append((fits + luck + (0 if h else 0.3), t))
    return [t["id"] for t in spread(scored, count, 2)]


# ---- finding genres

class GenreLookup:
    """Finds the genre of each song that has none in its file, once, on Apple's free public music search. The answers are
    kept in genres.json, so nothing is asked twice."""

    PACE, TROUBLE = 3.2, 40          # seconds between questions (Apple allows about 20 a minute), and after a failed one

    def __init__(self, file: Path):
        self.file = file
        try:
            d = json.loads(file.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            d = {}
        self.songs: dict[str, str] = d.get("songs") or {}
        self.artists: dict[str, str] = d.get("artists") or {}
        if d.get("way") != 2:            # 2 = asked through the artist's own list too, which has the explicit songs
            self.songs = {k: g for k, g in self.songs.items() if g}      # that Apple's search leaves out
        self.remaining, self.task = 0, None

    def save(self):
        tmp = self.file.with_suffix(".tmp")
        tmp.write_text(json.dumps({"songs": self.songs, "artists": self.artists, "way": 2}), encoding="utf-8")
        tmp.replace(self.file)

    def genre(self, t: dict) -> str | None:
        return self.songs.get(key(t)) or self.artists.get(primary(t["artist"])) or None

    @property
    def running(self) -> bool:
        return bool(self.task and not self.task.done())

    def stop(self):
        if self.task:
            self.task.cancel()
        self.task, self.remaining = None, 0

    def start(self, tracks: list[dict], http, changed):
        """`tracks`: the songs without a genre in their file. `changed()` is called when new genres are in."""
        if self.running:
            return
        todo: dict[str, dict[str, dict]] = {}
        for t in tracks:
            if key(t) not in self.songs:
                todo.setdefault(primary(t["artist"]), {}).setdefault(key(t), t)
        for t in tracks:                              # it was closed before their artist was asked for
            a = primary(t["artist"])
            if self.songs.get(key(t)) == "" and a and a not in self.artists:
                todo.setdefault(a, {})
        self.remaining = sum(len(v) for v in todo.values())
        if todo:
            self.task = asyncio.ensure_future(self._run(todo, http, changed))

    async def _run(self, todo, http, changed):
        since = 0

        async def ask(what, **query):
            nonlocal since
            for _ in range(5):
                got = await self.fetch(http, what, query)
                await asyncio.sleep(self.TROUBLE if got is None else self.PACE)
                if got is not None:
                    since += 1
                    return got
            raise ConnectionError

        def learned(k, g):
            self.songs[k] = g
            self.remaining -= 1

        async def song(t, artist):
            return match(t, await ask("search", term=f"{artist} {bare(t['title'])}", entity="song", limit="15"))

        try:
            # Artists with the most songs first: one question can answer many of them.
            for artist, mine in sorted(todo.items(), key=lambda kv: (-len(kv[1]), kv[0])):
                left = dict(mine)
                # One song: ask for it. More: the artist's own list answers most of them at once.
                if len(mine) == 1 or not artist:
                    for k, t in mine.items():
                        if (g := await song(t, artist)):
                            learned(k, g)
                            del left[k]
                if artist and (left or not mine):
                    # Only the artist with exactly this name: the first result can be anyone.
                    hit = next((r for r in await ask("search", term=artist, entity="musicArtist", limit="10")
                                if primary(r.get("artistName") or "") == artist), {})
                    self.artists[artist] = hit.get("primaryGenreName") or ""
                    if left and hit.get("artistId"):
                        theirs = await ask("lookup", id=str(hit["artistId"]), entity="song", limit="200")
                        for k, t in list(left.items()):
                            if (g := match(t, theirs)):
                                learned(k, g)
                                del left[k]
                for k, t in left.items():
                    learned(k, (await song(t, artist) if len(mine) > 1 and artist else None) or "")
                if since >= 40:
                    since = 0
                    self.save()
                    changed()
        except ConnectionError:
            pass                                      # no internet: again at the next start or the next hour
        finally:
            self.save()
        self.remaining = 0
        changed()

    @staticmethod
    async def fetch(http, what, query):
        try:
            async with http.get("https://itunes.apple.com/" + what, params=query) as r:
                return json.loads(await r.text()).get("results") if r.status == 200 else None
        except Exception:
            return None


def match(t: dict, results: list[dict]) -> str | None:
    """The genre of the result that is this song: same artist, same title (versions aside)."""
    artist, title, whole, best = norm(primary(t["artist"])), base(t["title"]), norm(t["title"]), None
    if not artist:
        return None
    for r in results:
        name, by, genre = r.get("trackName"), r.get("artistName"), r.get("primaryGenreName")
        if not name or not by or not genre or genre in ("Karaoke", "Music", "Fitness & Workout") or base(name) != title:
            continue
        who = norm(by)
        if not (who == artist or norm(primary(by)) == artist or (len(artist) >= 4 and artist in who)):
            continue
        if norm(name) == whole:
            return genre
        best = best or genre
    return best


def stamp(value) -> str:
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()[:16]
