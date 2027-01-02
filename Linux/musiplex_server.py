#!/usr/bin/env python3
"""Musiplex server for Linux and Windows (headless).

Speaks the same protocol as the Mac app, so the iPhone/iPad app connects to it
exactly like it connects to a Mac: found on the home network automatically
(Bonjour), or by its Tailscale address from anywhere.

- Library: ~/Music and ~/Documents/Songs (including Songs/Floaters), rescanned
  every few minutes; tags and artwork read with mutagen.
- Desktop window: http://127.0.0.1:7860/ (this computer only), opened by the
  Musiplex launcher in the app menu / taskbar.
- HTTP (port 7860): /ping, /catalog, /art/<id>, /file/<id>.<ext> (with Range),
  plus /pair, /floaters and /floater for other Musiplex servers (the Mac pulls
  new Floaters from here).
- WebSocket (port 7861): pairing (PIN), the shared playback session, playlist
  edits. This server has no speakers of its own: one of your devices is the
  speaker and the others mirror it, muted.

Memory: a few MB of metadata on top of Python itself (roughly 40-60 MB total).
"""

from __future__ import annotations

import argparse
import asyncio
import base64
import errno
import hashlib
import ipaddress
import json
import os
import random
import re
import secrets
import shutil
import socket
import subprocess
import sys
import time
import unicodedata
import urllib.parse
import uuid
from pathlib import Path

from aiohttp import ClientError, ClientSession, ClientTimeout, WSMsgType, web

import focus_mode
import lastfm
import song_sense

try:
    import mutagen
except ImportError:  # pragma: no cover - checked at startup
    mutagen = None

try:
    from zeroconf import IPVersion, ServiceInfo
    from zeroconf.asyncio import AsyncZeroconf
except ImportError:  # Bonjour is optional (Tailscale / typed address still work)
    AsyncZeroconf = None

AUDIO = {".mp3", ".m4a", ".mp4", ".aac", ".wav", ".aif", ".aiff", ".flac", ".ogg", ".opus", ".caf"}
WINDOWS = os.name == "nt"
VERSION = "4.6"
RELEASES = "https://api.github.com/repos/Mozaix/Musiplex/releases/latest"
# MUSIPLEX_CONFIG: Musiplex Online gives everyone's server a folder of its own. On Windows they all kept their
# things in %APPDATA% before 4.4, where Musiplex Online didn't find their keys: sign-in worked, music didn't.
CONFIG = (Path(os.environ["MUSIPLEX_CONFIG"]) if os.environ.get("MUSIPLEX_CONFIG") else Path(os.environ.get("APPDATA", Path.home())) / "Musiplex" if WINDOWS
          else Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")) / "musiplex")
HOME = Path.home()
FLOATERS = Path(os.environ.get("MUSIPLEX_FLOATERS", HOME / "Documents" / "Songs" / "Floaters"))
FILEBOX = Path(os.environ.get("MUSIPLEX_FILEBOX", HOME / "Documents" / "Musiplex File Box"))
# Device kinds that are windows of this computer showing the player (mini player, notch):
# they control playback but aren't speakers, so they're left out of the device list.
PANEL_KINDS = {"panel", "server"}


# Errors that mean the device is gone from the network (it left the house, or lost Wi-Fi).
_GONE = {getattr(errno, n) for n in ("ETIMEDOUT", "ENETDOWN", "ENETUNREACH", "EHOSTDOWN", "EHOSTUNREACH", "ECONNABORTED")
         if hasattr(errno, n)} | {10050, 10051, 10052, 10053, 10060, 10064, 10065}      # Windows' own numbers


# Devices you carry with you, and how long one has to be away before the music at home pauses (4.4.1).
CARRIED = {"iphone", "watch", "android"}
AWAY = 240


async def knock(address: str) -> bool:
    """Whether a phone is still on this network. An iPhone answers at this port even locked and with
    Musiplex asleep, and "nobody at this door" is an answer too."""
    try:
        _, w = await asyncio.wait_for(asyncio.open_connection(address, 62078), 5)
        w.close()
        return True
    except ConnectionRefusedError:
        return True
    except (OSError, asyncio.TimeoutError):
        return False


def dpapi(data: bytes, lock: bool) -> bytes:
    """Windows' own way to keep a secret for the person signed in to it."""
    import ctypes
    from ctypes import wintypes

    class Blob(ctypes.Structure):
        _fields_ = [("size", wintypes.DWORD), ("data", ctypes.POINTER(ctypes.c_char))]
    given, out = Blob(len(data), ctypes.create_string_buffer(data, len(data))), Blob()
    call = getattr(ctypes.windll.crypt32, "CryptProtectData" if lock else "CryptUnprotectData")
    if not call(ctypes.byref(given), None, None, None, None, 1, ctypes.byref(out)):      # 1: never show a window
        raise OSError("Windows couldn't do that")
    try:
        return ctypes.string_at(out.data, out.size)
    finally:
        ctypes.windll.kernel32.LocalFree(out.data)


def watch_link(transport) -> dict:
    """Checks the link every few seconds at the system level, so a device that left is noticed
    within about half a minute. A locked phone's system still answers these (unlike a ping,
    which the sleeping app can't), so it stays connected at home. Also remembers why the
    link ended: info["lost"] is True when the device vanished rather than hung up."""
    info = {"lost": False}
    sock = transport.get_extra_info("socket") if transport else None
    if sock is not None:
        try:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
            idle = getattr(socket, "TCP_KEEPIDLE", None) or getattr(socket, "TCP_KEEPALIVE", None)
            for opt, val in ((idle, 10), (getattr(socket, "TCP_KEEPINTVL", None), 6), (getattr(socket, "TCP_KEEPCNT", None), 4)):
                if opt is not None:
                    try:
                        sock.setsockopt(socket.IPPROTO_TCP, opt, val)
                    except OSError:
                        pass
            if hasattr(socket, "TCP_USER_TIMEOUT"):       # Linux: unanswered data gives up too
                sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_USER_TIMEOUT, 40000)
        except OSError:
            pass
    force = getattr(transport, "_force_close", None)
    if force is not None:
        def closing(exc, _force=force):
            if isinstance(exc, TimeoutError) or (isinstance(exc, OSError) and exc.errno in _GONE):
                info["lost"] = True
            return _force(exc)
        try:
            transport._force_close = closing
        except (AttributeError, TypeError):
            pass
    return info


def jam_page() -> str:
    """Listen Together's guest page (Client/jam.html)."""
    import sys
    here = Path(__file__).resolve().parent
    for p in (Path(getattr(sys, "_MEIPASS", here)) / "jam.html", here / "jam.html", here.parent / "Client" / "jam.html"):
        if p.is_file():
            return p.read_text(encoding="utf-8")
    return "<p>Listen Together isn't available here.</p>"


def client_page() -> Path | None:
    """The app's player page (Client/musiplex.html): next to this file, in the repo, or in the .exe."""
    import sys
    here = Path(__file__).resolve().parent
    for p in (Path(getattr(sys, "_MEIPASS", here)) / "musiplex.html", here / "musiplex.html",
              here.parent / "Client" / "musiplex.html"):
        if p.is_file():
            return p
    return None


# Apple's genre IDs for the public top-songs charts (Discover).
CHART_GENRES = {"pop": 14, "rock": 21, "hip-hop/rap": 18, "hip hop": 18, "rap": 18, "r&b/soul": 15, "r&b": 15,
                "soul": 15, "alternative": 20, "indie": 20, "dance": 17, "electronic": 7, "country": 6,
                "jazz": 11, "classical": 5, "latin": 12, "reggae": 24, "metal": 1153, "hard rock": 1152,
                "blues": 2, "folk": 10, "singer/songwriter": 10, "k-pop": 51, "soundtrack": 16, "christian": 22,
                "gospel": 22, "afrobeats": 1232, "house": 1050, "techno": 1050}


def found_song(title, artist, album, preview, art, url) -> dict:
    """A song found on the internet, with a cover big enough for a card."""
    return {"title": title, "artist": artist, "album": album or "", "preview": preview or "",
            "art": re.sub(r"/\d+x\d+bb", "/300x300bb", art or ""), "url": url or ""}


class Stats:
    """What you listen to, kept on this computer: plays and skips per song, the hours you
    play it, weekday vs weekend, and which songs you play after which. Powers Surprise,
    Guess and Your Taste (like the Mac, in a few KB)."""

    def __init__(self):
        self.file = CONFIG / "stats.json"
        data = Library._load(self.file, {})
        self.songs: dict[str, dict] = data.get("songs", {}) if isinstance(data, dict) else {}
        self.follows: dict[str, dict[str, int]] = data.get("follows", {}) if isinstance(data, dict) else {}
        self.dirty = False

    def _song(self, tid):
        return self.songs.setdefault(tid, {"p": 0, "s": 0, "h": [0] * 24, "w": [0, 0]})

    def played(self, tid, before=None, seconds=0.0):
        s = self._song(tid)
        t = time.localtime()
        # Per month and year, for Your Stats and Wrapped (4.2).
        for part, when, much in (("m", time.strftime("%Y-%m", t), 1), ("y", str(t.tm_year), 1), ("t", str(t.tm_year), round(seconds))):
            s.setdefault(part, {})
            s[part][when] = s[part].get(when, 0) + much
        s["p"] += 1
        s["h"][t.tm_hour] += 1
        s["w"][1 if t.tm_wday >= 5 else 0] += 1
        s["last"] = now()
        if before and before != tid:
            f = self.follows.setdefault(before, {})
            f[tid] = f.get(tid, 0) + 1
            if len(f) > 40:
                for k, _ in sorted(f.items(), key=lambda kv: kv[1])[:10]:
                    f.pop(k, None)
        self.dirty = True

    def skipped(self, tid):
        self._song(tid)["s"] += 1
        self.dirty = True

    def save(self):
        if self.dirty:
            self.dirty = False
            Library._save(self.file, {"songs": self.songs, "follows": self.follows})

    def like(self, tid) -> float:
        s = self.songs.get(tid)
        return 0.5 if not s else (s["p"] + 1) / (s["p"] + s["s"] + 2)

    def now_fit(self, tid) -> float:
        """How much this song belongs to this hour and kind of day (0..1)."""
        s = self.songs.get(tid)
        if not s or not s["p"]:
            return 0.0
        t = time.localtime()
        h = s["h"]
        near = h[t.tm_hour] + 0.5 * (h[(t.tm_hour - 1) % 24] + h[(t.tm_hour + 1) % 24])
        day = s["w"][1 if t.tm_wday >= 5 else 0] / max(1, sum(s["w"]))
        return min(1.0, near / max(1, s["p"])) * (0.5 + 0.5 * day)


def listening(tracks: list[dict], songs: dict[str, dict]) -> dict:
    """Your Stats and Wrapped for the web player (4.2): the same as the Mac's and iPhone's
    (Shared/Wrapped.swift). Worked out here from your own plays; nothing is sent anywhere."""
    t = time.localtime()
    year = str(t.tm_year - (1 if t.tm_mon == 1 else 0))
    months = [time.strftime("%Y-%m", t), f"{t.tm_year - (t.tm_mon == 1)}-{(t.tm_mon - 2) % 12 + 1:02d}"]

    def plays(s, period):
        if period == "all":
            return s.get("p", 0)
        if period == "recent":
            if "m" in s:
                return sum(s["m"].get(k, 0) for k in months)
            return min(s.get("p", 0), 3) if s.get("last", 0) > now() - 28 * 86400 else 0
        if "y" in s:
            return s["y"].get(year, 0)
        return s.get("p", 0) if s.get("last") and str(time.localtime(s["last"]).tm_year) == year else 0

    def report(period):
        top, artists, genres, hours, seconds, skips = [], {}, {}, [0] * 24, 0.0, 0
        for track in tracks:
            s = songs.get(track["id"])
            n = plays(s, period) if s else 0
            if not n:
                continue
            heard = (s.get("t") or {}).get(year) if period == "year" else None
            heard = heard or n * (track.get("duration") or 0) * 0.9
            seconds += heard
            skips += s.get("s", 0)
            top.append((n, track["id"]))
            for name in {a.strip() for a in re.split("[,&]", track["artist"]) if a.strip()}:
                artists[name] = artists.get(name, 0) + n
            if track.get("genre"):
                genres[track["genre"]] = genres.get(track["genre"], 0) + heard
            hours = [a + b for a, b in zip(hours, s.get("h") or [0] * 24)]
        whole = max(1.0, sum(genres.values()))
        rank = lambda d, n: sorted(d.items(), key=lambda kv: (-kv[1], kv[0]))[:n]
        return {"minutes": int(seconds / 60), "songs": len(top), "artists": len(artists), "plays": sum(n for n, _ in top), "skips": skips,
                "top": [{"id": i, "plays": n} for n, i in sorted(top, key=lambda x: (-x[0], x[1]))[:30]],
                "topArtists": [{"name": k, "plays": v} for k, v in rank(artists, 12)],
                "genres": [{"name": k, "share": round(v / whole, 3)} for k, v in rank(genres, 5)], "hours": hours}

    here = {track["id"] for track in tracks}
    lately = sorted(((s["last"], i) for i, s in songs.items() if s.get("last") and i in here), reverse=True)
    return {"year": int(year), "wrapped": t.tm_mon == 12 or (t.tm_mon, t.tm_mday) == (1, 1),
            "again": [i for _, i in lately[:12]], "recent": report("recent"), "all": report("all"), "yearly": report("year")}


def moment_name() -> str:
    t = time.localtime()
    part = ("morning" if 5 <= t.tm_hour < 12 else "afternoon" if t.tm_hour < 17 else
            "evening" if t.tm_hour < 22 else "night")
    return time.strftime("%A ").lower() + part


def song_key(title: str, artist: str) -> str:
    """Same song on two machines (the Mac's songKey): case, accents and punctuation ignored."""
    def norm(s):
        return "".join(ch for ch in unicodedata.normalize("NFKD", (s or "").casefold()) if ch.isalnum())
    return f"{norm(title)}|{norm(artist)}"


# Musiplex Online with two servers: both name songs as if they were in the main server's folder.
ID_FROM, ID_AS = os.environ.get("MUSIPLEX_ID_FROM"), os.environ.get("MUSIPLEX_ID_AS")


# Windows can't have these in a file's name, and no dot or space at its end. Songs from other devices
# do ("What?", "AC/DC: Live"): there, each is kept as a stand-in letter and shown as itself (4.4).
NOT_ON_WINDOWS = re.compile(r'[<>:"|?*\x00-\x1f]|[. ]$|^(?=(?:CON|PRN|AUX|NUL|COM\d|LPT\d)(?:\.|$)).', re.I)


def disk_name(rel: str) -> str:
    """How a path (with /) is written on a Windows disk."""
    return "/".join(NOT_ON_WINDOWS.sub(lambda m: chr(0xF000 + ord(m.group())), x) for x in rel.split("/"))


def real_name(rel: str) -> str:
    """disk_name, back again."""
    return "".join(chr(ord(c) - 0xF000) if "\uf001" <= c <= "\uf07f" else c for c in rel)


def track_id(path: str) -> str:
    """Same as the Mac: first 8 bytes of SHA-256 of the NFC path, as hex."""
    if WINDOWS:
        path = real_name(path)
    if ID_FROM and ID_AS and (path == ID_FROM or path.startswith(ID_FROM + os.sep)):
        # The first server's own way of writing it: C:\\Music\\Song or /music/Song (4.4: they may differ).
        path = ID_AS + path[len(ID_FROM):].replace(os.sep, "\\" if "\\" in ID_AS else "/")
    normal = unicodedata.normalize("NFC", path)
    return hashlib.sha256(normal.encode()).hexdigest()[:16]


def now() -> float:
    return time.time()


# Dates in the catalog use Apple's reference date (2001-01-01), like Swift's default encoder.
APPLE_EPOCH = 978307200.0


# --------------------------------------------------------------------------- library


# ---- the computer's own volume and output, for the ear under the volume bar

SPEAKER_WORDS = ("speaker", "soundbar", "boom", "flip", "charge", "sonos", "homepod", "tv", "hdmi", "displayport")
PHONE_WORDS = ("airpods", "beats", "headphone", "headset", "earbud", "buds", "ear")


def _looks_like_phones(name: str) -> bool:
    n = name.lower()
    return any(w in n for w in PHONE_WORDS) and not any(w in n for w in SPEAKER_WORDS)


def linux_sound_output():
    """PipeWire/PulseAudio: the default output's volume and whether it's headphones."""
    def run(*cmd):
        try:
            return subprocess.run(cmd, capture_output=True, text=True, timeout=2).stdout
        except (OSError, subprocess.SubprocessError):
            return ""
    v = None
    text = run("wpctl", "get-volume", "@DEFAULT_AUDIO_SINK@")      # "Volume: 0.45 [MUTED]"
    if text.startswith("Volume:"):
        try:
            v = 0.0 if "MUTED" in text else float(text.split()[1])
        except (IndexError, ValueError):
            v = None
    sink = run("pactl", "get-default-sink").strip()
    port = desc = ""
    if sink:
        if v is None:
            text = run("pactl", "get-sink-volume", sink)           # "Volume: front-left: 29491 /  45% / …"
            pcts = [int(w[:-1]) for w in text.split() if w.endswith("%") and w[:-1].isdigit()]
            if pcts:
                v = max(pcts) / 100
                if "yes" in run("pactl", "get-sink-mute", sink):
                    v = 0.0
        block = None
        for part in run("pactl", "list", "sinks").split("\nSink #"):
            if f"Name: {sink}" in part:
                block = part
                break
        for line in (block or "").splitlines():
            line = line.strip()
            if line.startswith("Active Port:"):
                port = line.split(":", 1)[1].strip().lower()
            elif line.startswith("Description:"):
                desc = line.split(":", 1)[1].strip()
    if v is None:
        return None
    phones = "headphone" in port or "headset" in port or _looks_like_phones(desc) or (
        "bluez" in sink and not any(w in desc.lower() for w in SPEAKER_WORDS))
    builtin = not phones and "speaker" in port
    return {"v": round(v, 3), "phones": phones, "builtin": builtin}


def windows_sound_output():
    """Windows Core Audio, through plain ctypes: the default output's master volume, mute,
    and form factor (headphones or headset)."""
    import ctypes
    from ctypes import POINTER, byref, c_float, c_int, c_uint, c_void_p, wintypes

    class GUID(ctypes.Structure):
        _fields_ = [("a", ctypes.c_ulong), ("b", ctypes.c_ushort), ("c", ctypes.c_ushort), ("d", ctypes.c_ubyte * 8)]

        def __init__(self, text):
            u = uuid.UUID(text)
            super().__init__(u.fields[0], u.fields[1], u.fields[2], (ctypes.c_ubyte * 8)(*u.bytes[8:]))

    class PROPERTYKEY(ctypes.Structure):
        _fields_ = [("fmtid", GUID), ("pid", wintypes.DWORD)]

    class PROPVARIANT(ctypes.Structure):
        _fields_ = [("vt", ctypes.c_ushort), ("r1", ctypes.c_ushort), ("r2", ctypes.c_ushort), ("r3", ctypes.c_ushort),
                    ("value", ctypes.c_ulonglong), ("pad", ctypes.c_ulonglong)]

    def call(obj, index, restype, *args):
        """Calls method `index` of a COM object's vtable."""
        vtbl = ctypes.cast(obj, POINTER(POINTER(c_void_p))).contents
        # byref(...) arguments go through as plain pointers.
        proto = ctypes.WINFUNCTYPE(restype, c_void_p, *[c_void_p if hasattr(a, "_obj") else type(a) for a in args])
        return proto(vtbl[index])(obj, *args)

    def release(obj):
        if obj:
            call(obj, 2, c_uint)

    ole32 = ctypes.windll.ole32
    ole32.CoInitializeEx(None, 0)                       # fine if this thread already has COM
    enum, dev, vol, store = c_void_p(), c_void_p(), c_void_p(), c_void_p()
    try:
        if ole32.CoCreateInstance(byref(GUID("BCDE0395-E52F-467C-8E3D-C4579291692E")), None, 23,
                                  byref(GUID("A95664D2-9614-4F35-A746-DE8DB63617E6")), byref(enum)) != 0:
            return None
        # IMMDeviceEnumerator::GetDefaultAudioEndpoint(eRender, eMultimedia, &device)
        if call(enum, 4, c_int, c_int(0), c_int(1), byref(dev)) != 0 or not dev:
            return None
        # IMMDevice::Activate(IID_IAudioEndpointVolume, CLSCTX_ALL, NULL, &volume)
        if call(dev, 3, c_int, byref(GUID("5CDF2C82-841E-4546-9722-0CF74078229A")), c_uint(23), c_void_p(), byref(vol)) != 0:
            return None
        level, muted = c_float(1), c_int(0)
        call(vol, 9, c_int, byref(level))               # GetMasterVolumeLevelScalar
        call(vol, 15, c_int, byref(muted))              # GetMute
        phones = False
        # IMMDevice::OpenPropertyStore(STGM_READ, &store) → PKEY_AudioEndpoint_FormFactor
        if call(dev, 4, c_int, c_uint(0), byref(store)) == 0 and store:
            key = PROPERTYKEY(GUID("1DA5D803-D492-4EDD-8C23-E0C0FFEE7F0E"), 0)
            pv = PROPVARIANT()
            if call(store, 5, c_int, byref(key), byref(pv)) == 0 and pv.vt == 19:    # VT_UI4
                phones = (pv.value & 0xFFFFFFFF) in (3, 5)                          # Headphones, Headset
        return {"v": 0.0 if muted.value else round(float(level.value), 3), "phones": phones, "builtin": False}
    finally:
        for o in (store, vol, dev, enum):
            release(o)

class Library:
    def __init__(self, roots: list[Path]):
        self.roots = roots
        self.art_dir = CONFIG / "art"
        self.art_dir.mkdir(parents=True, exist_ok=True)
        self.cache_file = CONFIG / "library.json"
        self.playlists_file = CONFIG / "playlists.json"
        self.mixes_file = CONFIG / "mixes.json"
        self.history_file = CONFIG / "history.json"
        self.details_file = CONFIG / "song-details.json"
        # Genres and how energetic songs sound, from your Mac (4.1.1): id -> {"genre", "energy"}
        self.details: dict[str, dict] = self._load(self.details_file, {})
        self.genres = song_sense.GenreLookup(CONFIG / "genres.json")
        # Your own changes to songs' details (4.2), by song: the files aren't touched. Covers you chose are in
        # `covers`, which goes to paired servers too (`art` is only what was found in the files).
        self.edits_file = CONFIG / "song-edits.json"
        self.edits: dict[str, dict] = self._load(self.edits_file, {})
        self.edits_seen = self._mtime(self.edits_file)
        self.covers = CONFIG / "covers"
        self.stamp = 0                           # goes up when songs or what's known about them change
        self.entries: dict[str, dict] = {}       # path -> {"mtime", "track"}
        self.paths: dict[str, str] = {}          # id -> path
        self.tracks: list[dict] = []
        self.playlists: list[dict] = self._load(self.playlists_file, [])
        self.history: list[dict] = self._load(self.history_file, [])
        cached = self._load(self.cache_file, {})
        if isinstance(cached, dict):
            self.entries = cached
        self._install()

    @staticmethod
    def _mtime(path: Path) -> int:
        try:
            return path.stat().st_mtime_ns
        except OSError:
            return 0

    def edit(self, tid: str, change: dict) -> bool:
        """Edit Song Info: new title, artist, album, genre or cover for one song."""
        if tid not in self.by_id or not isinstance(change, dict):
            return False
        mine = dict(self.edits.get(tid) or {})
        for k in ("title", "artist", "album", "genre"):
            if isinstance(change.get(k), str) and change[k].strip():
                mine[k] = change[k].strip()[:300]
        if isinstance(change.get("cover"), str):
            try:
                data = base64.b64decode(change["cover"], validate=True)
            except ValueError:
                return False
            if len(data) > 4 << 20 or not data.startswith((b"\xff\xd8\xff", b"\x89PNG\r\n\x1a\n")):       # pictures only
                return False
            self.covers.mkdir(parents=True, exist_ok=True)
            tmp = self.covers / f"{tid}.tmp"
            tmp.write_bytes(data)
            tmp.replace(self.covers / f"{tid}.jpg")
            mine["art"] = int(now())
        if mine == self.edits.get(tid):
            return False
        self.edits[tid] = mine
        self._save(self.edits_file, self.edits)
        self.edits_seen = self._mtime(self.edits_file)
        self._install()
        return True

    @staticmethod
    def _load(path: Path, default):
        try:
            return json.loads(path.read_text())
        except Exception:
            return default

    @staticmethod
    def _save(path: Path, value):
        tmp = path.with_suffix(".tmp")
        with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:       # keys are in some (4.4.1)
            f.write(json.dumps(value))
        if os.name != "nt":
            os.chmod(tmp, 0o600)
        tmp.replace(path)

    # ---- scanning

    def scan(self) -> bool:
        """Walks the music folders; reads tags only for new/changed files. Returns True if anything changed."""
        seen: dict[str, dict] = {}
        changed = False
        for root in self.roots:
            if not root.exists():
                continue
            for dirpath, dirnames, filenames in os.walk(root):
                dirnames[:] = [d for d in dirnames if not d.startswith(".")]
                for name in filenames:
                    if name.startswith(".") or Path(name).suffix.lower() not in AUDIO:
                        continue
                    path = os.path.join(dirpath, name)
                    try:
                        st = os.stat(path)
                    except OSError:
                        continue
                    old = self.entries.get(path)
                    if old and old.get("mtime") == st.st_mtime:
                        seen[path] = old
                        continue
                    track = self._read(path, st)
                    if track:
                        seen[path] = {"mtime": st.st_mtime, "track": track}
                        changed = True
        if set(seen) != set(self.entries):
            changed = True
        if (at := self._mtime(self.edits_file)) != self.edits_seen:      # changed at another of your servers
            self.edits, self.edits_seen, changed = self._load(self.edits_file, {}), at, True
        self.entries = seen
        if changed:
            self._save(self.cache_file, self.entries)
            self._install()
        return changed

    def _read(self, path: str, st) -> dict | None:
        tid = track_id(path)
        p = Path(path)
        title = artist = album = genre = None
        duration = 0.0
        if mutagen is not None:
            try:
                easy = mutagen.File(path, easy=True)
                if easy is not None:
                    duration = float(getattr(easy.info, "length", 0) or 0)
                    tags = easy.tags or {}
                    first = lambda k: (tags.get(k) or [None])[0]
                    title, artist, album, genre = first("title"), first("artist"), first("album"), first("genre")
                self._write_art(path, tid)
            except Exception:
                pass
        # Fall back to Artist/Album/Song folders and the file name.
        parts = p.parts
        if not artist and len(parts) >= 3:
            artist = parts[-3]
        if not album and len(parts) >= 2:
            album = parts[-2]
        if not title:
            import re
            title = re.sub(r"^(\d+-)?\d{1,3}[\s._-]+(?=\S)", "", real_name(p.stem))
        return {
            "id": tid, "title": title.strip() or real_name(p.stem), "artist": (artist or "Unknown Artist").strip(),
            "album": (album or "Unknown Album").strip(), "duration": duration,
            "ext": p.suffix.lower().lstrip("."), "size": st.st_size,
            "addedAt": getattr(st, "st_birthtime", st.st_mtime),   # seconds since 1970, like the Mac
            **({"genre": genre.strip()} if genre and genre.strip() else {}),
        }

    def _write_art(self, path: str, tid: str):
        target = self.art_dir / f"{tid}.jpg"
        if target.exists():
            return
        try:
            f = mutagen.File(path)
            data = None
            if f is None:
                return
            pictures = getattr(f, "pictures", None)          # FLAC
            if pictures:
                data = pictures[0].data
            tags = getattr(f, "tags", None)
            if data is None and tags is not None:
                for key in list(tags.keys()):
                    if key.startswith("APIC"):              # MP3
                        data = tags[key].data
                        break
                    if key == "covr" and tags[key]:          # M4A
                        data = bytes(tags[key][0])
                        break
            if data:
                target.write_bytes(data)
        except Exception:
            pass

    def _install(self):
        tracks = []
        self.paths = {}
        floaters = str(FLOATERS)
        for path, entry in self.entries.items():
            t = dict(entry["track"])             # a copy: what's looked up isn't in the file
            self.paths[t["id"]] = path
            d = self.details.get(t["id"]) or {}
            if not t.get("genre"):
                t["noGenre"] = True
                if (g := d.get("genre") or self.genres.genre(t)):
                    t["genre"] = g
            if isinstance(d.get("energy"), (int, float)):
                t["energy"] = d["energy"]
            if (e := self.edits.get(t["id"])):
                t.update({k: e[k] for k in ("title", "artist", "album", "genre") if e.get(k)})
                if e.get("genre"):
                    t.pop("noGenre", None)
                if e.get("art"):
                    t["artV"] = e["art"]        # a new number: devices ask for the cover again
            if path.startswith(floaters):
                t["floater"] = True
            else:
                t.pop("floater", None)
            tracks.append(t)
        tracks.sort(key=lambda t: t["title"].lower())
        self.tracks = tracks
        self.by_id = {t["id"]: t for t in tracks}
        self.stamp += 1

    # ---- catalog

    def catalog(self, extra_playlists: list[dict], settled=()) -> dict:
        settled = set(settled)
        floating = [t["id"] for t in sorted((t for t in self.tracks if t.get("floater") and t["id"] not in settled),
                                            key=lambda t: t.get("addedAt") or 0, reverse=True)]
        groups: dict[str, list[dict]] = {}
        for t in self.tracks:
            key = f"?|{t['artist']}" if t["album"] == "Unknown Album" else t["album"].lower()
            groups.setdefault(key, []).append(t)
        albums = []
        for key, items in groups.items():
            items.sort(key=lambda t: self.paths.get(t["id"], ""))
            artists = {t["artist"] for t in items}
            albums.append({"id": key, "name": items[0]["album"],
                           "subtitle": items[0]["artist"] if len(artists) == 1 else "Various Artists",
                           "trackIDs": [t["id"] for t in items]})
        albums.sort(key=lambda a: a["name"].lower())
        lists = extra_playlists + [
            {"id": p["id"], "name": p["name"], "subtitle": "mine", "trackIDs": [i for i in p["trackIDs"] if i in self.by_id]}
            for p in self.playlists
        ]
        return {"tracks": self.tracks, "albums": albums, "playlists": lists, "history": self.history[:100],
                "floating": floating}

    # ---- playlists (with version history, like the Mac)

    def _label(self, tid):
        t = self.by_id.get(tid)
        return f"{t['title']} — {t['artist']}" if t else "Unknown song"

    def _record(self, changes: list[dict], source: str):
        if not changes:
            return
        number = (self.history[0]["number"] if self.history else 0) + 1
        self.history.insert(0, {"number": number, "date": now() - APPLE_EPOCH, "source": source, "changes": changes})
        del self.history[500:]
        self._save(self.history_file, self.history)

    def _find(self, pid):
        return next((p for p in self.playlists if p["id"] == pid), None)

    def edit_playlist(self, pid, name, add, remove, source):
        p = self._find(pid) if pid else None
        changes = []
        if p is None:
            p = {"id": pid if pid and pid.startswith("my-") else f"my-{uuid.uuid4()}".upper().replace("MY-", "my-"),
                 "name": (name or "New Playlist").strip() or "New Playlist", "trackIDs": []}
            self.playlists.insert(0, p)
            changes.append({"playlist": p["name"], "kind": "created", "songs": [], "playlistID": p["id"]})
        elif name and name.strip() and name.strip() != p["name"]:
            changes.append({"playlist": name.strip(), "kind": "renamed", "songs": [], "detail": p["name"], "playlistID": p["id"]})
            p["name"] = name.strip()
        added = [i for i in (add or []) if i not in p["trackIDs"]]
        p["trackIDs"] = p["trackIDs"] + added
        if added:
            changes.append({"playlist": p["name"], "kind": "added", "songs": [self._label(i) for i in added],
                            "playlistID": p["id"], "ids": added})
        gone = [i for i in (remove or []) if i in p["trackIDs"]]
        p["trackIDs"] = [i for i in p["trackIDs"] if i not in gone]
        if gone:
            changes.append({"playlist": p["name"], "kind": "removed", "songs": [self._label(i) for i in gone],
                            "playlistID": p["id"], "ids": gone})
        self._save(self.playlists_file, self.playlists)
        self._record(changes, source)

    def from_computer(self, key: str, name: str, ids: list[str], source: str, pid: str | None = None,
                      who: str | None = None) -> bool:
        """A playlist sent from a computer's library (Send My Library). It keeps what each computer sent
        last time, so that computer's changes since then are made here, and changes made on a phone or
        another computer in the meantime stay. `pid`: a playlist that came from here (the computer made
        its own copy of it). True if anything changed."""
        own = pid is None
        if own:
            pid = "my-mac-" + hashlib.sha256(key.encode()).hexdigest()[:16]
        who = (who or source or "computer")[:80]
        name = (name or "Playlist").strip()[:200] or "Playlist"
        ids = list(dict.fromkeys(ids))
        p = self._find(pid)
        changes = []
        if p is None:
            p = {"id": pid, "name": name, "trackIDs": list(ids), "sent": {who: list(ids)}, "names": {who: name}}
            if own:
                p["keys"] = {who: key}
            self.playlists.append(p)
            changes.append({"playlist": name, "kind": "created", "songs": [], "playlistID": pid})
            if ids:
                changes.append({"playlist": name, "kind": "added", "songs": [self._label(i) for i in ids[:200]],
                                "playlistID": pid, "ids": ids})
        else:
            sent = p.setdefault("sent", {})
            names = p.setdefault("names", {})
            if own:
                p.setdefault("keys", {})[who] = key
            legacy = own and who not in sent and "fromMac" in p and len(sent) == 0
            before = p.pop("fromMac") if legacy else sent.get(who)
            prev_name = p.pop("macName", None) if legacy else names.get(who)
            if prev_name is not None and name != prev_name and name != p["name"]:
                changes.append({"playlist": name, "kind": "renamed", "songs": [], "detail": p["name"], "playlistID": pid})
                p["name"] = name
            names[who] = name
            if before is None:                   # this computer's first time with it: only what it adds
                added = [i for i in ids if i not in p["trackIDs"]]
                gone = []
                p["trackIDs"] = p["trackIDs"] + added
            elif p["trackIDs"] == before:        # not changed here since: the computer's order too
                added = [i for i in ids if i not in before]
                gone = [i for i in before if i not in ids]
                p["trackIDs"] = list(ids)
            else:
                added = [i for i in ids if i not in before and i not in p["trackIDs"]]
                gone = [i for i in before if i not in ids and i in p["trackIDs"]]
                p["trackIDs"] = [i for i in p["trackIDs"] if i not in gone] + added
            if added:
                changes.append({"playlist": p["name"], "kind": "added", "songs": [self._label(i) for i in added[:200]],
                                "playlistID": pid, "ids": added})
            if gone:
                changes.append({"playlist": p["name"], "kind": "removed", "songs": [self._label(i) for i in gone[:200]],
                                "playlistID": pid, "ids": gone})
            same = sent.get(who) == ids
            sent[who] = list(ids)
            if not changes and same:
                return False
        self._save(self.playlists_file, self.playlists)
        self._record(changes, source)
        return True

    def for_computer(self, who: str, rel) -> list[dict]:
        """What changed in each playlist since a computer last sent it (on a phone, the web, or
        another computer), for it to make the same changes in its own library. Songs by where they
        are in the music folder (`rel`: song ID → path, or None)."""
        out = []
        for p in self.playlists:
            sent = (p.get("sent") or {}).get(who)
            item = {"id": p["id"], "name": p["name"]}
            key = (p.get("keys") or {}).get(who)
            if key is not None:
                item["key"] = key
            if sent is None:
                item["new"] = True
                item["paths"] = [r for r in map(rel, p["trackIDs"]) if r]
            else:
                there = set(p["trackIDs"])
                was = set(sent)
                item["add"] = [r for r in (rel(i) for i in p["trackIDs"] if i not in was) if r]
                item["remove"] = [r for r in (rel(i) for i in sent if i not in there) if r]
                if not item["add"] and not item["remove"] and (p.get("names") or {}).get(who) == p["name"]:
                    continue
            out.append(item)
        return out

    def delete_playlist(self, pid, source):
        p = self._find(pid)
        if not p:
            return
        self.playlists.remove(p)
        self._save(self.playlists_file, self.playlists)
        self._record([{"playlist": p["name"], "kind": "deleted", "songs": [self._label(i) for i in p["trackIDs"]],
                       "playlistID": pid, "ids": p["trackIDs"]}], source)

    def reorder(self, ids):
        rank = {i: n for n, i in enumerate(ids)}
        self.playlists.sort(key=lambda p: rank.get(p["id"], 10**6))
        self._save(self.playlists_file, self.playlists)

    def revert(self, number, source):
        v = next((h for h in self.history if h["number"] == number), None)
        if not v:
            return
        for c in reversed(v["changes"]):
            pid = c.get("playlistID")
            if c["kind"] == "added" and pid:
                self.edit_playlist(pid, None, [], c.get("ids", []), f"{source} · undo 1.{number}")
            elif c["kind"] == "removed" and pid:
                self.edit_playlist(pid, None, c.get("ids", []), [], f"{source} · undo 1.{number}")
            elif c["kind"] == "renamed" and pid and c.get("detail"):
                self.edit_playlist(pid, c["detail"], [], [], f"{source} · undo 1.{number}")
            elif c["kind"] == "created" and pid:
                self.delete_playlist(pid, f"{source} · undo 1.{number}")
            elif c["kind"] == "deleted":
                self.edit_playlist(pid, c["playlist"], c.get("ids", []), [], f"{source} · undo 1.{number}")


# --------------------------------------------------------------------------- session

class Session:
    """The shared playback session. Authoritative here; devices follow it.
    Time is kept by the clock (this server has no audio output)."""

    def __init__(self, library: Library, on_change, stats: Stats | None = None):
        self.lib = library
        self.on_change = on_change
        self.stats = stats or Stats()
        self.on_heard = lambda track, seconds: None       # Last.fm (4.2)
        self.last_played: str | None = None
        self.state = {"queue": [], "index": 0, "isPlaying": False, "position": 0.0, "activeDevice": "",
                      "volume": 0.8, "shuffle": False, "repeatMode": "off", "crossfade": 0.0, "fade": 0.0}
        self.anchor_pos = 0.0
        self.anchor_at = now()
        self.unshuffled = None
        self.timer: asyncio.TimerHandle | None = None
        self.recent: list[str] = []
        self.heard: list[str] = []        # songs before this queue, for Back at its start (4.4)

    def saved(self) -> dict:
        """What's playing, to carry on with after a restart (4.4)."""
        s = self.state
        start = max(0, s["index"] - 50)
        return {"queue": s["queue"][start:start + 500], "index": s["index"] - start, "position": self.position()}

    def restore(self, was: dict):
        q, i = was.get("queue") or [], was.get("index") or 0
        if self.state["queue"] or not (0 <= i < len(q)) or q[i] not in self.lib.by_id:
            return
        before = [t for t in q[:i] if t in self.lib.by_id]
        self.state["queue"] = before + [t for t in q[i:] if t in self.lib.by_id]
        self.state["index"] = len(before)
        self._seek(float(was.get("position") or 0))

    def position(self) -> float:
        return self.anchor_pos + ((now() - self.anchor_at) * (self.state.get("rate") or 1) if self.state["isPlaying"] else 0)

    def current(self):
        q, i = self.state["queue"], self.state["index"]
        return q[i] if 0 <= i < len(q) else None

    def snapshot(self) -> dict:
        s = dict(self.state)
        s["position"] = self.position()
        return s

    def _seek(self, pos):
        self.anchor_pos = max(0.0, pos)
        self.anchor_at = now()

    def perform(self, c: dict):
        s = self.state
        action = c.get("action")
        pos = self.position()
        was = self.current()
        if action in ("toggle", "resume") and was is None:
            action = "surprise"           # nothing to carry on with: play something rather than nothing (4.4)
        self._seek(pos)
        s["fade"] = 0.0
        seek = None
        if action == "play":
            ids = c.get("ids") or []
            if not ids:
                return
            i = min(max(c.get("index") or 0, 0), len(ids) - 1)
            queue = list(ids)
            if s["shuffle"]:
                self.unshuffled = list(ids)
                cur = queue.pop(i)
                random.shuffle(queue)
                queue.insert(0, cur)
                i = 0
            else:
                self.unshuffled = None
            s["queue"], s["index"], s["isPlaying"] = queue, i, True
            s["radio"] = "surprise" if c.get("text") == "surprise" else None
            seek = 0
        elif action == "jump":
            i = c.get("index")
            if i is None or not (0 <= i < len(s["queue"])):
                return
            s["index"], s["isPlaying"], seek = i, True, 0
        elif action == "toggle":
            if self.current() is None:
                return
            s["isPlaying"] = not s["isPlaying"]
        elif action == "pause":
            s["isPlaying"] = False
        elif action == "resume":
            if self.current() is None:
                return
            s["isPlaying"] = True
        elif action in ("next", "auto"):
            self._listened(self.current(), pos, finished=action == "auto")
            if action == "auto" and s.get("sleepAt") == -1:
                s["sleepAt"], s["isPlaying"] = None, False
            self._autoplay()
            self._advance(auto=action == "auto")
            if action == "auto":
                s["fade"] = s["crossfade"]
            seek = 0
            self._smart_and_autoplay()
        elif action == "prev":
            if pos < 3:
                if s["index"] > 0:
                    s["index"] -= 1
                    if self.heard and self.heard[-1] == self.current():
                        self.heard.pop()
                else:
                    while self.heard:
                        before = self.heard.pop()
                        if before != was and before in self.lib.by_id:
                            s["queue"] = [before] + s["queue"]
                            break
            seek = 0
        elif action == "seek":
            seek = max(0.0, c.get("value") or 0)
        elif action == "volume":
            s["volume"] = min(max(c.get("value", s["volume"]), 0), 1)
        elif action == "crossfade":
            s["crossfade"] = min(max(c.get("value") or 0, 0), 12)
        elif action == "device":
            if c.get("text"):
                s["activeDevice"] = c["text"]
        elif action == "sleep":
            v = c.get("value") or 0
            s["sleepAt"] = None if not v else -1 if v < 0 else now() + v * 60
            self._watch_sleep()
        elif action == "rate":
            v = min(max(c.get("value") or 1, 0.5), 2)
            s["rate"] = None if abs(v - 1) < 0.01 else v
        elif action == "autoplay":
            s["autoplay"] = not (s.get("autoplay") is None or s.get("autoplay"))
            if s["autoplay"]:
                s["autoplay"] = None
        elif action == "jam":
            s["jam"] = (c.get("text") or "")[:12] or None
        elif action == "radio":
            text = c.get("text") or ""
            ids = self.radio(text[5:] if text.startswith("song:") else None, text[7:] if text.startswith("artist:") else None)
            if ids:
                self.perform({"action": "play", "ids": ids, "index": 0})
                s["radio"] = "radio"
                self.on_change()
            return
        elif action == "shuffle" and c.get("value") in (0, 1, 2):
            # 0 off, 1 Shuffle, 2 Smart Shuffle (4.6). Without a value, as older apps send it: the next of the three.
            step = (2 if s.get("smart") else 1) if s["shuffle"] else 0
            for _ in range((int(c["value"]) - step) % 3):
                self.perform({"action": "shuffle"})
            return
        elif action == "shuffle" and s["shuffle"] and not s.get("smart"):
            s["smart"] = True          # third setting: Smart Shuffle
        elif action == "shuffle":
            s["smart"] = None
            s["shuffle"] = not s["shuffle"]
            cur = self.current()
            if s["shuffle"]:
                self.unshuffled = list(s["queue"])
                if cur:
                    rest = s["queue"][:s["index"]] + s["queue"][s["index"] + 1:]
                    random.shuffle(rest)
                    s["queue"], s["index"] = [cur] + rest, 0
            elif self.unshuffled and cur in self.unshuffled:
                s["queue"], s["index"] = self.unshuffled, self.unshuffled.index(cur)
                self.unshuffled = None
        elif action == "repeat":
            s["repeatMode"] = {"off": "all", "all": "one", "one": "off"}[s["repeatMode"]]
        elif action in ("playNext", "enqueue"):
            ids = c.get("ids") or []
            if not ids:
                return
            if not s["queue"]:
                s["queue"], s["index"], s["isPlaying"], seek = list(ids), 0, True, 0
            elif action == "playNext":
                s["queue"][s["index"] + 1:s["index"] + 1] = ids
            else:
                s["queue"] += ids
        elif action == "surprise":
            first = self.pick()
            if first:
                return self.perform({"action": "play", "ids": [first], "index": 0, "text": "surprise"})
            return
        else:
            return
        if seek is not None:
            self._seek(seek)
        if was and action != "prev" and self.current() != was:
            self.heard = (self.heard + [was])[-50:]
        self._keep_surprise_going()
        self._schedule()
        self.on_change()

    def _advance(self, auto):
        s = self.state
        if not s["queue"]:
            return
        if auto and s["repeatMode"] == "one":
            return
        cur = self.current()
        if cur:
            self.recent = (self.recent + [cur])[-60:]
        if s["index"] + 1 < len(s["queue"]):
            s["index"] += 1
        else:
            s["index"] = 0
            if auto and s["repeatMode"] == "off":
                s["isPlaying"] = False

    def _listened(self, tid, pos, finished):
        """A play (heard to the end, or past half) or a skip (left early), for Surprise and Guess."""
        t = self.lib.by_id.get(tid or "")
        if not t:
            return
        d = t.get("duration") or 0
        if finished or (d and pos >= d * 0.5):
            self.stats.played(tid, self.last_played, d if finished else pos)
            self.on_heard(t, d if finished else pos)
            self.last_played = tid
        elif pos < 30 and (not d or pos < d * 0.4):
            self.stats.skipped(tid)

    def pick(self):
        """Surprise: songs you often play after this one, the same genre or artist, what you
        like at this time of day, a little discovery, never something heard lately."""
        if not self.lib.tracks:
            return None
        cur = self.lib.by_id.get(self.current() or "")
        # Nor another copy or version of one of those (4.1.1).
        avoid = {song_sense.key(self.lib.by_id[i]) for i in {*self.recent, *self.state["queue"][-30:]} if i in self.lib.by_id}
        pool = [t for t in self.songs() if song_sense.key(t) not in avoid] or self.lib.tracks
        if len(pool) > 600:
            pool = random.sample(pool, 600)
        st = self.stats
        follows = st.follows.get(cur["id"], {}) if cur else {}
        top = max(follows.values(), default=1)
        weights = []
        for t in pool:
            w = 0.3 + st.like(t["id"]) + 1.5 * st.now_fit(t["id"])
            if follows.get(t["id"]):
                w += 3 * follows[t["id"]] / top
            if cur and t.get("genre") and t.get("genre") == cur.get("genre"):
                w += 1.0
            if cur and t["artist"] == cur["artist"]:
                w += 0.6
            if t["id"] not in st.songs:
                w += 0.25          # a little discovery
            weights.append(w)
        return random.choices(pool, weights=weights)[0]["id"]

    def songs(self) -> list[dict]:
        """One of each song in the library (copies and versions put together)."""
        return song_sense.songs(self.lib.tracks, self.stats.songs)

    def guess(self, size=25) -> list[str]:
        """Guess: songs for this moment (hour and kind of day), from what you play then."""
        st = self.stats
        mine = self.songs()
        scored = sorted(((st.now_fit(t["id"]) * st.like(t["id"]), t["id"]) for t in mine), reverse=True)
        ids = [i for score, i in scored if score > 0][:size]
        if len(ids) < size:               # not much history yet: fill from your favourite genres
            liked = sorted(mine, key=lambda t: -st.like(t["id"]))
            genres = {t.get("genre") for t in liked[:50] if t.get("genre")}
            extra = [t["id"] for t in mine if t["id"] not in ids and (not genres or t.get("genre") in genres)]
            random.Random(time.strftime("%Y%m%d%H")).shuffle(extra)
            ids += extra[:size - len(ids)]
        return ids

    def radio(self, song=None, artist=None, count=50) -> list[str]:
        """Song or artist radio: the seed, then songs that fit (same genre and artist, what you play after it)."""
        tracks = self.lib.tracks
        seed = self.lib.by_id.get(song or "")
        if artist:
            mine = [t for t in tracks if t["artist"].lower() == artist.lower()]
            if not mine:
                return []
            seed = max(mine, key=lambda t: self.stats.like(t["id"]))
        if not seed:
            return []
        st, follows = self.stats, self.stats.follows.get(seed["id"], {})
        def score(t):
            w = st.like(t["id"]) + random.random() * 0.6
            w += 2 if t.get("genre") and t.get("genre") == seed.get("genre") else 0
            w += 1.5 if t["artist"] == seed["artist"] else 0
            w += 2 * min(1, follows.get(t["id"], 0) / 3)
            return w
        rest = sorted((t for t in self.songs() if song_sense.key(t) != song_sense.key(seed)), key=score, reverse=True)
        out, per = [seed["id"]], {}
        for t in rest:
            if per.get(t["artist"], 0) >= (8 if artist else 3):
                continue
            per[t["artist"]] = per.get(t["artist"], 0) + 1
            out.append(t["id"])
            if len(out) >= count:
                break
        return out

    def mixes(self) -> list[dict]:
        """Made for You: a mix per favourite genre, Discover, moods, Forgotten Favorites (song_sense.py)."""
        return song_sense.mixes(self.lib.tracks, self.stats.songs)

    def _smart_and_autoplay(self):
        s = self.state
        cur = self.current()
        if s["shuffle"] and s.get("smart") and cur:
            self.smart_count = getattr(self, "smart_count", 0) + 1
            if self.smart_count >= 3:
                self.smart_count = 0
                nxt = self.pick()
                if nxt and nxt not in s["queue"]:
                    s["queue"].insert(s["index"] + 1, nxt)

    def _autoplay(self):
        """Autoplay: on the last song, add one that fits so the music keeps going."""
        s = self.state
        if s.get("autoplay", None) is not False and s.get("radio") != "surprise" and s["repeatMode"] == "off" \
                and s["isPlaying"] and s["queue"] and s["index"] == len(s["queue"]) - 1:
            nxt = self.pick()
            if nxt:
                s["queue"].append(nxt)

    def _watch_sleep(self):
        if getattr(self, "sleep_timer", None):
            self.sleep_timer.cancel()
            self.sleep_timer = None
        at = self.state.get("sleepAt")
        if at and at > 0:
            def fire():
                if self.state.get("sleepAt") and self.state["sleepAt"] > 0:
                    self.state["sleepAt"] = None
                    self.perform({"action": "pause"})
            self.sleep_timer = asyncio.get_running_loop().call_later(max(1, at - now()), fire)

    def _keep_surprise_going(self):
        s = self.state
        if s.get("radio") == "surprise" and len(s["queue"]) - s["index"] <= 2:
            nxt = self.pick()
            if nxt:
                s["queue"].append(nxt)

    def _schedule(self):
        """Moves to the next song when this one ends (crossfade seconds early)."""
        if self.timer:
            self.timer.cancel()
            self.timer = None
        cur = self.lib.by_id.get(self.current() or "")
        if not self.state["isPlaying"] or not cur or cur["duration"] <= 0:
            return
        lead = self.state["crossfade"] if self.state["crossfade"] and cur["duration"] > self.state["crossfade"] + 2 else 0
        remaining = (cur["duration"] - lead - self.position()) / (self.state.get("rate") or 1) + (0 if lead else 0.8)
        loop = asyncio.get_running_loop()
        self.timer = loop.call_later(max(0.2, remaining), lambda: self.perform({"action": "auto"}))


# --------------------------------------------------------------------------- server

class Server:
    def __init__(self, args):
        CONFIG.mkdir(parents=True, exist_ok=True)
        cfg_file = CONFIG / "config.json"
        cfg = Library._load(cfg_file, {})
        if not cfg.get("token"):
            cfg["token"] = secrets.token_hex(16)
            cfg["pin"] = f"{secrets.randbelow(10**6):06d}"
        cfg.setdefault("name", args.name or f"{socket.gethostname()} ({'Windows' if WINDOWS else 'Linux'})")
        Library._save(cfg_file, cfg)
        self.token, self.pin, self.name = cfg["token"], cfg["pin"], cfg["name"]
        # Online (Musiplex Online): one of these per person, behind musiplex_cloud.py, which
        # handles sign-in. Listens on this machine only and leaves out the home-computer parts.
        self.cloud = bool(getattr(args, "cloud", False))
        self.http_port = 7860 + args.port_offset
        self.ws_port = 7861 + args.port_offset
        self.default_folders = args.music or ["~/Music", "~/Documents/Songs"]
        roots = self.music_roots(cfg.get("folders") or [])
        FLOATERS.mkdir(parents=True, exist_ok=True)
        self.library = Library(roots)
        self.stats = Stats()
        self.lastfm = lastfm.LastFM(CONFIG / "lastfm.json")
        self.session = Session(self.library, self.state_changed, self.stats)
        self.saved_spot = None
        self.session.on_heard = lambda t, seconds: None if self.mac_plays() else self.lastfm.heard(t, seconds)
        self.ui_hook = None          # set by the Windows app: shows its windows (main, mini)
        self.guess_cache: tuple[str, list[str]] | None = None
        self.mix_cache: tuple[str, list[dict]] | None = None
        self.sent_mixes = self.library._load(self.library.mixes_file, {})    # your Mac's, see library_playlists
        self.jam_adds: dict[str, float] = {}
        self.jam_taps: dict[str, float] = {}
        self.awake = False
        self.clients: dict[web.WebSocketResponse, dict] = {}
        self.seen_seqs: dict[str, list[int]] = {}
        self.pin_tries: dict[str, list[float]] = {}   # address -> recent wrong PINs (4.1)
        self.away: dict[str, asyncio.Task] = {}       # phones that dropped off the network (4.4.1)
        self.used_at = 0.0                            # when a phone last used the player
        self.remote: dict | None = None        # what a linked Mac is playing (for the window)
        self.remote_commands: list[dict] = []  # buttons pressed for it, sent back in its next report
        # The chain: while a linked Mac is on, phones that connect here are passed
        # straight through to it (one shared session). Its key is kept so phones
        # that got it from the Mac still get in here when the Mac is off.
        self.cfg_file, self.cfg = cfg_file, cfg
        self.leader: dict | None = cfg.get("leader")
        self.leader_at = 0.0
        self.client: ClientSession | None = None
        # Live link to the linked Mac (for the window): its session and songs.
        self.mac_ws = None
        self.mac_state: dict | None = None
        self.mac_state_at = 0.0
        self.mac_tracks: dict[str, dict] = {}
        self.mac_keys: dict[str, str] = {}
        # Focus mode: shared with the linked Mac and every phone. This computer's ID in it is
        # the one it uses on the Mac's link, so the Mac knows who turned it on.
        self.server_id = "server-" + self.token[:12]
        self.focus = focus_mode.Focus(CONFIG, self.server_id, socket.gethostname().split(".")[0] or self.name, self.focus_changed)
        self.stay_awake = bool(cfg.get("stayAwake"))
        self.inhibitors: list[subprocess.Popen] = []

    # ---- focus mode and staying awake

    def focus_changed(self):
        """Focus changed here: tell every device, and the linked Mac."""
        msg = {"type": "focus", "text": self.focus.json()}
        self.broadcast(msg)
        if self.mac_ws is not None:
            asyncio.ensure_future(self.send(self.mac_ws, msg))

    def apply_awake(self):
        """Windows: don't sleep while music plays; with Stay awake on, keep the screen on too.
        Linux: only Stay awake (asks the desktop, and systemd for computers without one)."""
        if WINDOWS:
            flags = 0x80000000 | (0x1 if self.awake or self.stay_awake else 0) | (0x2 if self.stay_awake else 0)
            try:
                import ctypes
                ctypes.windll.kernel32.SetThreadExecutionState(ctypes.c_uint(flags))
            except Exception:
                pass
            return
        self.inhibitors = [p for p in self.inhibitors if p.poll() is None]
        if self.stay_awake and not self.inhibitors:
            why = "Stay awake is on in Musiplex"
            for cmd in (["systemd-inhibit", "--what=idle", "--who=Musiplex", f"--why={why}", "--mode=block"],
                        ["kde-inhibit", "--power", "--screenSaver"],
                        ["gnome-session-inhibit", "--inhibit", "idle", "--reason", why]):
                if shutil.which(cmd[0]):
                    try:
                        self.inhibitors.append(subprocess.Popen([*cmd, "sleep", "infinity"], stdin=subprocess.DEVNULL,
                                                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                                                start_new_session=True))
                    except OSError:
                        pass
        elif not self.stay_awake:
            for p in self.inhibitors:
                try:
                    os.killpg(p.pid, 15)         # it and the `sleep` it runs
                except OSError:
                    pass
            for p in self.inhibitors:
                try:
                    p.wait(1)
                except subprocess.TimeoutExpired:
                    p.kill()
            self.inhibitors = []

    def set_awake(self, on: bool):
        """Called on the server's own thread."""
        self.stay_awake = on
        self.cfg["stayAwake"] = on
        Library._save(self.cfg_file, self.cfg)
        self.apply_awake()

    # ---- helpers

    def music_roots(self, folders) -> list[Path]:
        """Default folders, imported ones, and always Floaters (even with --music)."""
        roots = [Path(p).expanduser() for p in list(self.default_folders) + list(folders)]
        if not any(FLOATERS.resolve().is_relative_to(r.resolve()) for r in roots if r.exists()):
            roots.append(FLOATERS)
        return roots

    @staticmethod
    def addresses():
        """This computer's IPv4 addresses, found fresh each time (nothing is stored)."""
        found: list[str] = []
        if not WINDOWS:
            try:
                out = subprocess.run(["ip", "-4", "-o", "addr", "show", "scope", "global"],
                                     capture_output=True, text=True).stdout
                found = [line.split()[3].split("/")[0] for line in out.splitlines() if len(line.split()) > 3]
            except Exception:
                pass
        if not found and sys.platform == "darwin":
            # A Mac has no `ip`. Looking up its own name instead can take half a minute on some networks, and
            # everything waits for it (4.5).
            try:
                out = subprocess.run(["/sbin/ifconfig"], capture_output=True, text=True, timeout=5).stdout
                found = re.findall(r"^\s+inet (\d+\.\d+\.\d+\.\d+)", out, re.M)
            except Exception:
                pass
        if not found:   # Windows (or none of these): every adapter's address, plus the one with the default route
            try:
                found = [a[4][0] for a in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET)]
            except OSError:
                found = []
            try:
                with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
                    s.connect(("192.0.2.1", 9))   # no packet is sent; just picks the outgoing interface
                    found.insert(0, s.getsockname()[0])
            except OSError:
                pass
        out: list[str] = []
        for ip in found:
            if ip not in out and not ip.startswith(("127.", "169.254.")):
                out.append(ip)
        return out

    @staticmethod
    def is_tailscale(ip):
        a = ip.split(".")
        return len(a) == 4 and a[0] == "100" and 64 <= int(a[1]) <= 127

    def lan_ip(self):
        return next((ip for ip in self.addresses() if not self.is_tailscale(ip)), "")

    def tailscale_ip(self):
        return next((ip for ip in self.addresses() if self.is_tailscale(ip)), None)

    def phones(self):
        """Devices that can play the sound (not the mini player or notch windows)."""
        return [c for c in self.clients.values() if c["authed"] and c.get("kind") not in PANEL_KINDS]

    def devices(self):
        return [{"id": c["deviceID"], "name": c["name"], "kind": c["kind"]} for c in self.phones()]

    def pin_ok(self, pin, address) -> bool:
        """The PIN has six digits, so tries are counted: 10 wrong ones from one device (100 from all)
        in 15 minutes, and no PIN is taken from it for a while. Devices already paired use their key."""
        if not pin:
            return False
        since, address = time.time() - 900, str(address or "")
        self.pin_tries = {a: kept for a, tries in self.pin_tries.items() if (kept := [t for t in tries if t > since])}
        mine = self.pin_tries.get(address, [])
        if len(mine) >= 10 or sum(map(len, self.pin_tries.values())) >= 100:
            return False
        if secrets.compare_digest(str(pin).encode(), str(self.pin).encode()):
            self.pin_tries.pop(address, None)
            return True
        self.pin_tries[address] = mine + [time.time()]
        return False

    def known_token(self, t) -> bool:
        return bool(t) and (t == self.token or (self.leader is not None and t == self.leader.get("token")))

    def authorized(self, request) -> bool:
        return self.known_token(request.query.get("t"))

    def leader_live(self) -> bool:
        """The linked Mac reported in the last 20 s (it does every 2-6 s while it's on)."""
        return self.leader is not None and now() - self.leader_at < 20

    def for_leader(self, request) -> bool:
        return self.leader_live() and request.query.get("t") == self.leader["token"]

    async def proxy(self, request):
        """Passes a phone's request through to the linked Mac (catalog, art, songs with Range)."""
        url = f"http://{self.leader['host']}:{self.leader['http']}{request.path_qs}"
        headers = {k: v for k, v in request.headers.items() if k.lower() in ("range", "if-range")}
        try:
            async with self.client.get(url, headers=headers) as r:
                keep = ("content-type", "content-length", "content-range", "accept-ranges", "last-modified", "etag")
                resp = web.StreamResponse(status=r.status, headers={k: v for k, v in r.headers.items() if k.lower() in keep})
                await resp.prepare(request)
                async for chunk in r.content.iter_chunked(1 << 16):
                    await resp.write(chunk)
                await resp.write_eof()
                return resp
        except (ClientError, asyncio.TimeoutError, ConnectionResetError):
            return web.Response(status=502)

    async def send(self, ws, msg: dict):
        try:
            await ws.send_str(json.dumps(msg))
        except Exception:
            pass

    def broadcast(self, msg: dict):
        for ws in [w for w, c in self.clients.items() if c["authed"]]:
            asyncio.ensure_future(self.send(ws, msg))

    def state_changed(self):
        self.broadcast({"type": "state", "state": self.session.snapshot()})
        if self.session.state["isPlaying"] and not self.mac_plays():
            self.lastfm.playing(self.library.by_id.get(self.session.current() or ""))

    def mac_plays(self) -> bool:
        """The sound is on your Mac, which logs its own music to Last.fm: never count a song twice."""
        active = self.session.state["activeDevice"]
        return any(c["deviceID"] == active and c.get("standby") for c in self.clients.values())

    def catalog_bytes(self):
        moment = time.strftime("%A ") + ("morning" if 5 <= time.localtime().tm_hour < 12 else
                                          "afternoon" if time.localtime().tm_hour < 17 else
                                          "evening" if time.localtime().tm_hour < 22 else "night")
        moment = moment_name()
        if not self.guess_cache or self.guess_cache[0] != moment + time.strftime("%H"):
            self.guess_cache = (moment + time.strftime("%H"), self.session.guess())
        extra = [{"id": "auto-surprise", "name": "Surprise", "subtitle": "auto", "trackIDs": []},
                 {"id": "auto-guess", "name": "Guess", "subtitle": f"auto · {moment}", "trackIDs": self.guess_cache[1]}]
        today = f"{time.strftime('%Y%m%d')} {self.library.stamp}"
        if not self.mix_cache or self.mix_cache[0] != today:
            self.mix_cache = (today, self.session.mixes())
        extra += self.made_for_you(self.mix_cache[1])
        return json.dumps(self.library.catalog(extra, self.cfg.get("settled") or [])).encode()

    def made_for_you(self, own: list[dict]) -> list[dict]:
        """The mixes your Mac made (4.1): it knows genres and plays this server doesn't, and then every
        device shows the same ones. They're new every day, so after a day without that Mac the ones made here come
        first again (4.6; a week before)."""
        sent = [{**m, "trackIDs": [i for i in m.get("trackIDs") or [] if i in self.library.by_id]}
                for m in self.sent_mixes.get("lists") or []]
        sent = [m for m in sent if len(m["trackIDs"]) >= 5]
        if not sent:
            return own
        if now() - self.sent_mixes.get("at", 0) < 26 * 3600:
            return sent
        have = {m["id"] for m in own}
        return own + [m for m in sent if m["id"] not in have]

    def keep_mixes(self, lists, root) -> bool:
        """Keeps the mixes a computer sent with its playlists. True if they changed."""
        out = []
        for m in lists[:12]:
            if not isinstance(m, dict) or not isinstance(m.get("paths"), list) or not re.fullmatch(r"auto-[a-z0-9-]{1,40}", str(m.get("id"))):
                continue
            if m["id"] in ("auto-surprise", "auto-guess"):
                continue
            rels = [self.library_path(str(p)) for p in m["paths"][:200]]
            out.append({"id": m["id"], "name": str(m.get("name") or "")[:60], "subtitle": "auto · " + str(m.get("subtitle") or "")[:120],
                        "trackIDs": [track_id(str(root / r)) for r in rels if r is not None]})
        if not out:
            return False
        changed = out != self.sent_mixes.get("lists")
        # The day it was sent is saved now and then, so the file (and its copies on other servers) stays put.
        if changed or now() - self.sent_mixes.get("at", 0) > 43200:
            self.sent_mixes = {"at": now(), "lists": out}
            Library._save(self.library.mixes_file, self.sent_mixes)
        return changed

    def keep_details(self, details: dict, root) -> bool:
        """Keeps each song's genre and how energetic it sounds, as your Mac found them (4.1.1). True if they changed."""
        out = {}
        for raw, d in list(details.items())[:50000]:
            rel = self.library_path(str(raw))
            if rel is None or not isinstance(d, dict):
                continue
            one = {}
            if isinstance(d.get("genre"), str) and d["genre"].strip():
                one["genre"] = d["genre"].strip()[:60]
            if isinstance(d.get("energy"), (int, float)) and 0 <= d["energy"] <= 1:
                one["energy"] = round(float(d["energy"]), 3)
            if one:
                out[track_id(str(root / rel))] = one
        # Added to what another computer sent before.
        both = {**self.library.details, **out}
        if both == self.library.details:
            return False
        self.library.details = both
        Library._save(self.library.details_file, both)
        self.library._install()
        return True

    # ---- genres (4.1.1)

    def genres_on(self) -> bool:
        return bool(self.cfg.get("findGenres")) and not self.cloud

    def find_genres(self):
        """Looks up songs without a genre, if you turned that on."""
        if self.genres_on() and self.client:
            self.library.genres.start([t for t in self.library.tracks if t.get("noGenre") and not self.library.details.get(t["id"], {}).get("genre")],
                                      self.client, self.genres_found)

    def genres_found(self):
        self.library._install()
        self.broadcast({"type": "library"})

    async def genre_finder(self):
        while True:
            await asyncio.sleep(20)
            self.find_genres()
            await asyncio.sleep(3600)

    async def local_genres(self, request):
        """Your Taste › Find genres online."""
        if not self.local(request, write=True):
            return web.Response(status=403)
        self.cfg["findGenres"] = bool((await request.json()).get("on"))
        Library._save(self.cfg_file, self.cfg)
        if self.genres_on():
            self.find_genres()
        else:
            self.library.genres.stop()
        return web.json_response(self.genre_state())

    def genre_state(self) -> dict:
        return {"on": self.genres_on(), "remaining": self.library.genres.remaining if self.library.genres.running else 0,
                "missing": sum(1 for t in self.library.tracks if not t.get("genre"))}

    # ---- HTTP

    async def ping(self, request):
        return web.Response(text="musiplex")

    async def catalog(self, request):
        if not self.authorized(request):
            return web.Response(status=401)
        if self.for_leader(request):
            return await self.proxy(request)
        resp = web.Response(body=self.catalog_bytes(), content_type="application/json")
        resp.enable_compression()          # gzip when the phone accepts it: about a fifth of the size
        return resp

    async def art(self, request):
        if not self.authorized(request):
            return web.Response(status=401)
        if self.for_leader(request):
            return await self.proxy(request)
        tid = "".join(ch for ch in request.match_info["id"] if ch in "0123456789abcdef")
        path = self.library.covers / f"{tid}.jpg"
        if not path.exists():
            path = self.library.art_dir / f"{tid}.jpg"
        if not path.exists():
            return web.Response(status=404)
        # Kept on the device (3.3.8): a cover is fetched once, not again every time it's shown.
        return web.FileResponse(path, headers={"Content-Type": "image/jpeg",
                                               "Cache-Control": "private, max-age=31536000, immutable"})

    async def listening(self, request):
        """Your Stats and Home's "Play again" (4.2)."""
        if not self.authorized(request):
            return web.Response(status=401)
        if self.for_leader(request):
            return await self.proxy(request)
        return web.json_response(listening(self.library.tracks, self.stats.songs), headers={"Cache-Control": "no-store"})

    async def suggestions(self, request):
        """Home's suggestions (4.6): songs of yours you hardly play, and songs you don't have from Apple's free search
        and charts (only artist and genre names are sent, and only while a Home shows that part). New every day."""
        if not self.authorized(request):
            return web.Response(status=401)
        if self.for_leader(request):
            return await self.proxy(request)
        day, tracks, looking = time.strftime("%Y%m%d"), self.library.tracks, False
        out = {"library": song_sense.suggested(tracks, self.stats.songs)}
        if request.query.get("internet"):
            kept = self.suggest = getattr(self, "suggest", None) or Library._load(CONFIG / "suggested.json", {})
            task = getattr(self, "suggest_task", None)
            if kept.get("day") != day and not (task and not task.done()) and now() - getattr(self, "suggest_tried", 0) > 300:
                self.suggest_tried = now()
                task = self.suggest_task = asyncio.ensure_future(self.find_suggestions(day, list(tracks)))
            looking = bool(task and not task.done())
            out["internet"] = kept.get("songs") or []
        return web.json_response({**out, "looking": looking}, headers={"Cache-Control": "no-store"})

    async def find_suggestions(self, day, tracks):
        """Half by artists you play, half by others from the charts of the genres you play most."""
        r, plays = random.Random(f"internet {day}"), {}
        for t in tracks:
            if t["artist"] and t["artist"] != "Unknown Artist":
                plays[t["artist"]] = plays.get(t["artist"], 0) + 1 + 3 * self.stats.songs.get(t["id"], {}).get("p", 0)
        artists = sorted(plays, key=lambda a: (-plays[a], a))
        known, weight = {song_sense.primary(a) for a in artists}, {}
        for t in tracks:
            if (g := (t.get("genre") or "").strip().lower()) in CHART_GENRES:
                weight[CHART_GENRES[g]] = weight.get(CHART_GENRES[g], 0) + 1 + 3 * self.stats.songs.get(t["id"], {}).get("p", 0)
        some = artists[:24]
        r.shuffle(some)
        mine, others = [], []
        for a in some[:8]:
            mine += [s for s in await self.apple_songs(a, 25, artistTerm=True) if song_sense.primary(s["artist"]) == song_sense.primary(a)]
            await asyncio.sleep(0.4)
        for gid in sorted(weight, key=lambda g: (-weight[g], g))[:3] or [14, 18]:          # no genres: pop and hip-hop
            others += [s for s in await self.apple_chart(gid, 100) if song_sense.primary(s["artist"]) not in known]
        r.shuffle(mine)
        r.shuffle(others)
        have, per, out = {song_sense.key(t) for t in tracks}, {}, []
        have |= {song_sense.key(s) for s in self.suggest.get("songs") or []}          # nor yesterday's
        rows = [iter(mine), iter(others)]
        while len(out) < 24 and rows:
            for row in list(rows):
                for s in row:
                    k, who = song_sense.key(s), song_sense.primary(s["artist"])
                    if k not in have and per.get(who, 0) < 2:
                        have.add(k)
                        per[who] = per.get(who, 0) + 1
                        out.append(s)
                        break
                else:
                    rows.remove(row)
        if len(out) >= 5:                    # fewer: no internet, and yesterday's stay
            self.suggest = {"day": day, "songs": out[:24]}
            Library._save(CONFIG / "suggested.json", self.suggest)

    async def apple_songs(self, term, limit, artistTerm=False):
        """Songs from Apple's free music search: [{"title", "artist", "album", "preview", "art", "url"}]."""
        try:
            async with self.client.get("https://itunes.apple.com/search", timeout=ClientTimeout(total=12), params={
                    "term": term, "media": "music", "entity": "song", "limit": str(limit), **({"attribute": "artistTerm"} if artistTerm else {})}) as r:
                data = json.loads(await r.text())
            return [found_song(x.get("trackName"), x.get("artistName"), x.get("collectionName"), x.get("previewUrl"),
                               x.get("artworkUrl100"), x.get("trackViewUrl")) for x in data.get("results", []) if x.get("trackName") and x.get("artistName")]
        except Exception:
            return []

    async def apple_chart(self, gid, limit=50):
        """A genre's current top songs."""
        try:
            async with self.client.get(f"https://itunes.apple.com/us/rss/topsongs/limit={limit}/genre={gid}/json", timeout=ClientTimeout(total=12)) as r:
                data = json.loads(await r.text())
            out = []
            for e in data.get("feed", {}).get("entry", []):
                links = e.get("link") or []
                preview = next((l["attributes"]["href"] for l in links if isinstance(l, dict)
                                and l.get("attributes", {}).get("im:assetType") == "preview"), "")
                title, artist = e.get("im:name", {}).get("label"), e.get("im:artist", {}).get("label")
                if title and artist:
                    out.append(found_song(title, artist, e.get("im:collection", {}).get("im:name", {}).get("label"), preview,
                                          (e.get("im:image") or [{}])[-1].get("label", ""), e.get("id", {}).get("label")))
            return out
        except Exception:
            return []

    async def file(self, request):
        if not self.authorized(request):
            return web.Response(status=401)
        if self.for_leader(request):
            return await self.proxy(request)
        tid = request.match_info["name"].split(".")[0]
        path = self.library.paths.get(tid)
        if not path or not os.path.exists(path):
            return web.Response(status=404)
        return web.FileResponse(path)  # handles Range requests

    async def jam(self, request):
        """Listen Together: friends on your Wi-Fi add songs from their phone's browser, with the code."""
        path = request.path
        if path == "/jam":
            return web.Response(text=jam_page(), content_type="text/html")
        code = self.session.state.get("jam")
        if not code or request.query.get("c") != code:
            return web.Response(status=403)
        lib = self.library
        if path == "/jam/state":
            s = self.session.state
            cur = lib.by_id.get(self.session.current() or "")
            nxt = [lib.by_id[i] for i in s["queue"][s["index"] + 1:s["index"] + 6] if i in lib.by_id]
            t = now()
            return web.json_response({"name": socket.gethostname().split(".")[0], "playing": s["isPlaying"],
                                      "now": {"id": cur["id"], "title": cur["title"], "artist": cur["artist"],
                                              "duration": cur.get("duration") or 0} if cur else None,
                                      "position": self.session.position(), "stamp": t, "clock": t,
                                      "rate": s.get("rate") or 1, "audio": True,
                                      "next": [{"id": t["id"], "title": t["title"], "artist": t["artist"]} for t in nxt]},
                                     headers={"Cache-Control": "no-store"})
        song = lambda t: {"id": t["id"], "title": t["title"], "artist": t["artist"]}
        if path == "/jam/search":
            words = (request.query.get("q") or "").lower().split()
            hits = ([t for t in lib.tracks if all(w in f"{t['title']} {t['artist']} {t['album']}".lower() for w in words)][:40]
                    if words else random.sample(lib.tracks, min(30, len(lib.tracks))))
            return web.json_response({"songs": [song(t) for t in hits]})
        # Albums and playlists (3.3.8): friends can look through them and play from them.
        if path == "/jam/browse":
            cat = lib.catalog([])
            pick = lambda lists: [{"id": a["id"], "name": a["name"], "subtitle": "" if a.get("subtitle") == "mine" else a.get("subtitle") or "",
                                   "count": len(a["trackIDs"]), "cover": a["trackIDs"][0]} for a in lists if a["trackIDs"]]
            return web.json_response({"albums": pick(cat["albums"]), "playlists": pick(cat["playlists"])})
        def listed(kind, lid):
            cat = lib.catalog([])
            return next((a for a in cat["albums" if kind == "album" else "playlists"] if a["id"] == lid), None)
        if path == "/jam/list":
            found = listed(request.query.get("kind"), request.query.get("id") or "")
            if not found:
                return web.Response(status=404)
            return web.json_response({"name": found["name"], "subtitle": "" if found.get("subtitle") == "mine" else found.get("subtitle") or "",
                                      "songs": [song(lib.by_id[i]) for i in found["trackIDs"] if i in lib.by_id]})
        # Online, every guest comes through the gateway, which spaces out each guest's taps itself.
        who = "" if self.cloud else request.remote or "?"
        if path in ("/jam/control", "/jam/play") and request.method == "POST":
            # Pause, skip and play: a moment apart per guest, so nobody can hammer it.
            if who and now() - self.jam_taps.get(who, 0) < 0.7:
                return web.Response(status=429)
            self.jam_taps[who] = now()
            if path == "/jam/control":
                a = request.query.get("a")
                if a not in ("toggle", "next", "prev"):
                    return web.Response(status=400)
                self.session.perform({"action": a})
                return web.json_response({"ok": True})
            kind, lid = request.query.get("kind"), request.query.get("id") or ""
            if kind == "song":
                if lid not in lib.by_id:
                    return web.Response(status=400)
                self.session.perform({"action": "play", "ids": [lid], "index": 0})
                return web.json_response({"ok": True})
            found = listed(kind, lid)
            ids = [i for i in (found or {}).get("trackIDs", []) if i in lib.by_id]
            if not ids:
                return web.Response(status=404)
            first = request.query.get("song")
            self.session.perform({"action": "play", "ids": ids, "index": ids.index(first) if first in ids else 0})
            return web.json_response({"ok": True})
        if path == "/jam/add" and request.method == "POST":
            tid = request.query.get("id") or ""
            if tid not in lib.by_id:
                return web.Response(status=400)
            if who and now() - self.jam_adds.get(who, 0) < 4:
                return web.Response(status=429)
            self.jam_adds[who] = now()
            self.session.perform({"action": "enqueue", "ids": [tid]})
            return web.json_response({"ok": True})
        if path.startswith("/jam/file/"):
            # The song itself (3.3.9), so a friend can listen along on their own phone.
            tid = "".join(ch for ch in path[10:] if ch in "0123456789abcdef")
            f = lib.paths.get(tid)
            return web.FileResponse(f) if tid in lib.by_id and f and os.path.exists(f) else web.Response(status=404)
        if path.startswith("/jam/art/"):
            tid = "".join(ch for ch in path[9:] if ch in "0123456789abcdef")
            art = lib.art_dir / f"{tid}.jpg"
            return (web.FileResponse(art, headers={"Cache-Control": "private, max-age=31536000, immutable"})
                    if tid and art.exists() else web.Response(status=404))
        return web.Response(status=404)

    async def focus_state(self, request):
        """Focus, for a phone that isn't connected right now (a blocked app was just opened)."""
        if not self.authorized(request):
            return web.Response(status=401)
        if self.for_leader(request):
            return await self.proxy(request)
        return web.Response(text=self.focus.json(), content_type="application/json", headers={"Cache-Control": "no-store"})

    async def pair(self, request):
        """Another Musiplex (your Mac) trades the PIN for the token, to pull Floaters."""
        if not self.pin_ok(request.query.get("pin"), request.remote):
            await asyncio.sleep(1)
            return web.Response(status=401)
        return web.json_response({"token": self.token, "name": self.name,
                                  "hosts": [h for h in [self.lan_ip(), self.tailscale_ip()] if h]})

    async def floaters(self, request):
        if not self.authorized(request):
            return web.Response(status=401)
        items = []
        for p in sorted(FLOATERS.iterdir()) if FLOATERS.exists() else []:
            if p.is_file() and not p.name.startswith(".") and p.suffix.lower() in AUDIO:
                st = p.stat()
                items.append({"name": p.name, "size": st.st_size, "mtime": st.st_mtime})
        return web.json_response(items)

    async def floater(self, request):
        if not self.authorized(request):
            return web.Response(status=401)
        name = os.path.basename(request.query.get("name", ""))
        path = FLOATERS / name
        if not name or not path.is_file():
            return web.Response(status=404)
        return web.FileResponse(path)

    # ---- desktop window (only from this computer)

    def local(self, request, write=False) -> bool:
        """Only this computer, through its own address (stops other sites and other machines)."""
        if request.remote not in ("127.0.0.1", "::1"):
            return False
        host = request.host.rsplit(":", 1)[0].strip("[]")
        if host not in ("127.0.0.1", "localhost", "::1"):
            return False
        return not write or request.headers.get("X-Musiplex") == "1"

    async def dashboard(self, request):
        if not self.local(request):
            return web.Response(text="musiplex")
        return web.Response(text=DASHBOARD.replace("__VERSION__", DASHBOARD_VERSION), content_type="text/html",
                            headers={"Cache-Control": "no-store"})

    async def local_status(self, request):
        if not self.local(request):
            return web.Response(status=403)
        cur = self.library.by_id.get(self.session.current() or "")
        floaters = []
        if FLOATERS.exists():
            floaters = sorted((p for p in FLOATERS.iterdir() if p.is_file() and not p.name.startswith(".")
                               and p.suffix.lower() in AUDIO), key=lambda p: p.stat().st_mtime, reverse=True)
        return web.json_response({
            "name": self.name, "songs": len(self.library.tracks), "pin": self.pin,
            "lan": self.lan_ip(), "tailscale": self.tailscale_ip(), "devices": self.devices(),
            "state": self.session.snapshot(),
            "current": {k: cur.get(k) for k in ("id", "title", "artist", "album", "duration")} if cur else None,
            "hasArt": bool(cur and (self.library.art_dir / f"{cur['id']}.jpg").exists()),
            "floatersPath": str(FLOATERS), "floaters": [p.name for p in floaters[:50]],
            "floaterCount": len(floaters), "remote": self.remote_view(), "macLink": self.mac_ws is not None, "version": DASHBOARD_VERSION},
            headers={"Cache-Control": "no-store"})

    # ---- the full app window and its panels (this computer only)

    async def app_page(self, request):
        page = client_page()
        if page is None:
            return web.Response(status=404, text="Musiplex app page is missing")
        return web.FileResponse(page, headers={"Cache-Control": "no-store", "Content-Type": "text/html; charset=utf-8"})

    async def workload_page(self, request):
        """Workload (school tasks) as an app window on Linux: its page, served from here."""
        import sys as _sys
        here = Path(__file__).resolve().parent
        for p in (Path(getattr(_sys, "_MEIPASS", here)) / "workload.html", here / "workload.html",
                  here.parent / "Workload" / "Web" / "workload.html"):
            if p.is_file():
                return web.FileResponse(p, headers={"Cache-Control": "no-store", "Content-Type": "text/html; charset=utf-8"})
        return web.Response(status=404, text="Workload isn't installed here")

    # Sign-ins to Musiplex Online made in this computer's window (4.4.1): kept here instead of in the page. On Windows
    # encrypted by Windows itself (only this person, on this PC, can read them), elsewhere in a file only they can open.

    @staticmethod
    def seal(text: str) -> str:
        return "dpapi:" + base64.b64encode(dpapi(text.encode(), True)).decode() if WINDOWS and text else text

    @staticmethod
    def unseal(text) -> str | None:
        if not isinstance(text, str) or not text.startswith("dpapi:"):
            return text
        try:
            return dpapi(base64.b64decode(text[6:]), False).decode()
        except (OSError, ValueError):
            return None

    async def local_keys(self, request):
        if not self.local(request, write=True) if request.method == "POST" else not self.local(request):
            return web.Response(status=403)
        file = CONFIG / "online-keys.json"
        if request.method == "POST":
            keys = await request.json()
            if not isinstance(keys, dict) or not all(isinstance(v, str) and len(v) < 500 for v in keys.values()):
                return web.Response(status=400)
            Library._save(file, {"keys": self.seal(json.dumps(keys))})
            return web.json_response({})
        try:
            keys = json.loads(self.unseal(Library._load(file, {}).get("keys")) or "{}")
        except ValueError:
            keys = {}
        return web.json_response(keys, headers={"Cache-Control": "no-store"})

    async def local_token(self, request):
        """The app window on this computer signs in without a PIN."""
        if not self.local(request):
            return web.Response(status=403)
        return web.json_response({"token": self.token, "name": self.name, "computer": socket.gethostname(),
                                  "windows": WINDOWS, "version": VERSION, "keys": True, "pin": self.pin, "lan": self.lan_ip(),
                                  "tailscale": self.tailscale_ip(), "floatersPath": str(FLOATERS),
                                  "fileboxPath": str(FILEBOX)},
                                 headers={"Cache-Control": "no-store"})

    async def local_focus(self, request):
        """The Focus page in this computer's window. POST {"action", "value"} changes something."""
        if request.method == "POST":
            if not self.local(request, write=True):
                return web.Response(status=403)
            try:
                body = await request.json()
            except ValueError:
                return web.Response(status=400)
            action = str(body.get("action") or "")
            if action in ("install", "uninstall"):
                asyncio.ensure_future(self.focus.install(remove=action == "uninstall"))   # waits for your password
                await asyncio.sleep(0)
                return web.json_response(self.focus.view())
            problem = self.focus.change(action, body.get("value"))
            return web.json_response({**self.focus.view(), **({"problem": problem} if problem else {})})
        if not self.local(request):
            return web.Response(status=403)
        return web.json_response(self.focus.view(), headers={"Cache-Control": "no-store"})

    async def local_focus_apps(self, request):
        """Apps on this computer that can go on the list."""
        if not self.local(request):
            return web.Response(status=403)
        find = focus_mode.windows_apps if WINDOWS else focus_mode.linux_apps
        try:
            apps = await asyncio.get_running_loop().run_in_executor(None, find)
        except Exception as e:
            print("focus: couldn't list the apps:", repr(e), flush=True)
            apps = []
        return web.json_response([{"id": a["id"], "name": a["name"], "open": bool(a.get("open"))} for a in apps])

    async def local_awake(self, request):
        """Stay awake: this computer and its screen don't sleep until you turn it off."""
        if request.method == "POST":
            if not self.local(request, write=True):
                return web.Response(status=403)
            self.set_awake((await request.json()).get("on") is True)
        elif not self.local(request):
            return web.Response(status=403)
        return web.json_response({"on": self.stay_awake})

    async def local_browser(self, request):
        """Browser: opens your home page in a new window of this computer's Chromium-type browser
        (the one the Musiplex window uses), or the default browser."""
        if not self.local(request, write=True):
            return web.Response(status=403)
        url = str((await request.json()).get("url") or "")
        if not url.startswith(("https://", "http://")):
            return web.Response(status=400)
        if os.name == "nt":
            import webbrowser
            webbrowser.open(url)
            return web.json_response({"ok": True})
        for b in ("chromium", "brave", "brave-browser", "google-chrome-stable", "google-chrome", "vivaldi",
                  "microsoft-edge-stable"):
            if shutil.which(b):
                cmd = [b, "--new-window", url]
                break
        else:
            cmd = ["xdg-open", url]
        try:
            subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                             start_new_session=True)
        except OSError:
            return web.json_response({"ok": False})
        return web.json_response({"ok": True})

    async def local_ui(self, request):
        if not self.local(request, write=True):
            return web.Response(status=403)
        what = (await request.json()).get("show", "main")
        if self.ui_hook:
            self.ui_hook(what)
            return web.json_response({"ok": True})
        return web.json_response({"ok": False})

    async def local_folders(self, request):
        """Music folders: the defaults plus ones you import."""
        if request.method == "POST":
            if not self.local(request, write=True):
                return web.Response(status=403)
            body = await request.json()
            folders = list(self.cfg.get("folders") or [])
            add, remove = body.get("add"), body.get("remove")
            if isinstance(add, str) and add.strip():
                path = str(Path(add.strip()).expanduser())
                if not Path(path).is_dir():
                    return web.json_response({"error": "That folder doesn't exist."}, status=400)
                if path not in folders:
                    folders.append(path)
            if isinstance(remove, str):
                folders = [f for f in folders if f != remove]
            self.cfg["folders"] = folders
            Library._save(self.cfg_file, self.cfg)
            self.library.roots = self.music_roots(folders)
            if await asyncio.get_running_loop().run_in_executor(None, self.library.scan):
                self.broadcast({"type": "library"})
        elif not self.local(request):
            return web.Response(status=403)
        return web.json_response({"defaults": [str(Path(p).expanduser()) for p in self.default_folders],
                                  "folders": list(self.cfg.get("folders") or []), "songs": len(self.library.tracks)})

    def settle_floaters(self, ids):
        """Floaters put in a playlist from any device leave the Floating list."""
        fl = [i for i in ids if isinstance(i, str) and (self.library.by_id.get(i) or {}).get("floater")]
        settled = set(self.cfg.get("settled") or [])
        if fl and not settled.issuperset(fl):
            self.cfg["settled"] = sorted(settled.union(fl))[-5000:]
            Library._save(self.cfg_file, self.cfg)

    async def floater_add(self, request):
        """A song from a phone's Floaters folder: saved to Floaters, where the library picks it up.
        Answers with the ID it will have (the same on every Musiplex server)."""
        if not self.authorized(request):
            return web.Response(status=401)
        name = os.path.basename(request.query.get("name", "")).strip()[:180]
        if not name or name.startswith(".") or Path(name).suffix.lower() not in AUDIO:
            return web.Response(status=400)
        FLOATERS.mkdir(parents=True, exist_ok=True)
        part = FLOATERS / f".incoming-{secrets.token_hex(8)}"
        try:
            with open(part, "wb") as f:
                while chunk := await request.content.read(1 << 20):
                    f.write(chunk)
            if request.content_length is not None and part.stat().st_size != request.content_length:
                raise ConnectionError("cut short")
            target = FLOATERS / name
            stem, n = target.stem, 1
            while target.exists():
                target = FLOATERS / f"{stem} ({n}){target.suffix}"
                n += 1
            part.rename(target)
        except Exception:
            part.unlink(missing_ok=True)
            return web.Response(status=500)
        if getattr(self, "rescan_now", None):
            self.rescan_now.set()          # show up in seconds, not at the next 20 s check
        return web.json_response({"id": track_id(str(target)), "name": target.name})

    @staticmethod
    def library_path(raw: str) -> Path | None:
        """A song's place inside the music folder, from the path a computer sends (Artist/Album/Song.m4a):
        no hidden parts, no climbing out, at most 6 folders deep."""
        parts = [unicodedata.normalize("NFC", x.strip())[:120] for x in raw.replace("\\", "/").split("/")]
        parts = [x for x in parts if x and x not in (".", "..")]
        if not parts or len(parts) > 7 or any(x.startswith(".") for x in parts) or Path(parts[-1]).suffix.lower() not in AUDIO:
            return None
        return Path(*(disk_name(x) if WINDOWS else x for x in parts))

    async def library_files(self, request):
        """The songs in the first music folder (path and size), so a computer can send only what's missing."""
        if not self.authorized(request):
            return web.Response(status=401)
        root = self.library.roots[0] if self.library.roots else None

        def walk():
            out = []
            if root and root.exists():
                for dirpath, dirnames, filenames in os.walk(root):
                    dirnames[:] = [d for d in dirnames if not d.startswith(".")]
                    for name in filenames:
                        if name.startswith(".") or Path(name).suffix.lower() not in AUDIO:
                            continue
                        full = Path(dirpath) / name
                        try:
                            out.append({"path": real_name(full.relative_to(root).as_posix()) if WINDOWS else full.relative_to(root).as_posix(), "size": full.stat().st_size})
                        except OSError:
                            pass
            return out
        return web.json_response({"files": await asyncio.get_running_loop().run_in_executor(None, walk)})

    async def library_add(self, request):
        """A song sent from a computer's library, kept at the same place inside the music folder
        (?path=Artist/Album/Song.m4a). Already here with the same size: kept as it is."""
        if not self.authorized(request) or not self.library.roots:
            return web.Response(status=401)
        rel = self.library_path(request.query.get("path", ""))
        if rel is None:
            return web.Response(status=400)
        root = self.library.roots[0]
        target = root / rel
        if target.exists() and request.content_length is not None and target.stat().st_size == request.content_length:
            return web.json_response({"id": track_id(str(target)), "path": real_name(rel.as_posix()), "kept": True})
        target.parent.mkdir(parents=True, exist_ok=True)
        part = target.parent / f".incoming-{secrets.token_hex(8)}"
        try:
            with open(part, "wb") as f:
                while chunk := await request.content.read(1 << 20):
                    f.write(chunk)
            if request.content_length is not None and part.stat().st_size != request.content_length:
                raise ConnectionError("cut short")
            part.replace(target)
        except Exception:
            part.unlink(missing_ok=True)
            return web.Response(status=500)
        if getattr(self, "rescan_now", None):
            self.rescan_now.set()
        return web.json_response({"id": track_id(str(target)), "path": real_name(rel.as_posix())})

    async def library_playlists(self, request):
        """Playlists from a computer's library, after its songs: {"source": "…", "playlists":
        [{"key": "…", "name": "…", "paths": ["Artist/Album/Song.m4a", …]}]}. Each keeps its place here
        when it's sent again (by its key), and the songs are the ones sent with /library/add."""
        if not self.authorized(request) or not self.library.roots:
            return web.Response(status=401)
        try:
            body = await request.json()
            lists = body.get("playlists")
            if not isinstance(lists, list) or len(lists) > 2000:
                raise ValueError
        except (ValueError, AttributeError):
            return web.json_response({"error": "That wasn't a list of playlists."}, status=400)
        root = self.library.roots[0]
        source = str(body.get("source") or "Mac")[:60]
        # Which computer this is (3.3.6): its own name for what it sent last time.
        who = str(body.get("computer") or source)[:80]
        changed = 0
        for item in lists:
            if not isinstance(item, dict) or not isinstance(item.get("paths"), list):
                continue
            key = str(item.get("key") or "")[:200]
            pid = str(item.get("id") or "")[:80] or None
            if pid is not None and not pid.startswith("my-"):
                pid = None
            if not key and pid is None:
                continue
            ids = []
            for raw in item["paths"][:20000]:
                rel = self.library_path(str(raw))
                if rel is not None:
                    ids.append(track_id(str(root / rel)))
            if self.library.from_computer(key or pid, str(item.get("name") or ""), ids, source, pid=pid, who=who):
                changed += 1
        mixed = isinstance(body.get("mixes"), list) and self.keep_mixes(body["mixes"], root)
        if isinstance(body.get("details"), dict):
            mixed = self.keep_details(body["details"], root) or mixed
        if changed or mixed:
            self.broadcast({"type": "library"})
        answer = {"playlists": len(lists), "changed": changed}
        if body.get("computer"):
            answer["changes"] = self.library.for_computer(who, self.rel_path)
        return web.json_response(answer)

    def rel_path(self, tid: str) -> str | None:
        """A song's place in the first music folder (Artist/Album/Song.m4a), if it's there."""
        path = self.library.paths.get(tid)
        if not path or not self.library.roots:
            return None
        try:
            return Path(path).relative_to(self.library.roots[0]).as_posix()
        except ValueError:
            return None

    async def local_floating(self, request):
        """Floaters you've already put in a playlist leave the Floating list."""
        if not self.local(request, write=True):
            return web.Response(status=403)
        body = await request.json()
        settled = set(self.cfg.get("settled") or [])
        settled.update(i for i in body.get("settle") or [] if isinstance(i, str))
        self.cfg["settled"] = sorted(settled)[-5000:]
        Library._save(self.cfg_file, self.cfg)
        return web.json_response({"settled": self.cfg["settled"]})

    async def local_taste(self, request):
        """Your Taste: your genres (by plays, else by how many songs) and unplayed songs that fit."""
        if not self.local(request):
            return web.Response(status=403)
        counts: dict[str, list] = {}
        for t in self.library.tracks:
            g = (t.get("genre") or "").strip()
            if not g:
                continue
            c = counts.setdefault(g, [0, 0])
            c[0] += 1
            c[1] += self.stats.songs.get(t["id"], {}).get("p", 0)
        genres = sorted(({"name": g, "songs": c[0], "plays": c[1]} for g, c in counts.items()),
                        key=lambda x: (-x["plays"], -x["songs"]))[:12]
        top = {g["name"] for g in genres[:4]}
        played = song_sense.heard(self.library.tracks, self.stats.songs)
        unplayed = [t["id"] for t in self.session.songs() if t.get("genre") in top and song_sense.key(t) not in played]
        random.Random(time.strftime("%Y%m%d")).shuffle(unplayed)
        settled = self.cfg.get("settled") or []
        return web.json_response({"genres": genres, "suggested": unplayed[:20], "settled": settled, "find": self.genre_state(),
                                  "plays": sum(s["p"] for s in self.stats.songs.values())})

    async def local_discover(self, request):
        """New songs in a genre that aren't in your library, from Apple's free public search and
        charts (only the genre and artist names are sent), with 30-second previews."""
        if not self.local(request):
            return web.Response(status=403)
        genre = (request.query.get("genre") or "").strip()[:60]
        if not genre:
            return web.json_response([])
        have = {song_key(t["title"], t["artist"]) for t in self.library.tracks}
        artists: dict[str, int] = {}
        for t in self.library.tracks:
            if (t.get("genre") or "").lower() == genre.lower():
                artists[t["artist"]] = artists.get(t["artist"], 0) + 1 + self.stats.songs.get(t["id"], {}).get("p", 0)
        found, per_artist = [], {}

        def add(songs):
            for s in songs:
                k = song_key(s["title"], s["artist"])
                if k in have or per_artist.get(s["artist"].lower(), 0) >= 2:
                    continue
                have.add(k)
                per_artist[s["artist"].lower()] = per_artist.get(s["artist"].lower(), 0) + 1
                found.append(s)

        gid = CHART_GENRES.get(genre.lower())
        if gid:
            add(await self.apple_chart(gid))
        for artist, _ in sorted(artists.items(), key=lambda kv: -kv[1])[:4]:
            add(await self.apple_songs(artist, 15))
        if len(found) < 20:
            add(await self.apple_songs(genre, 50))
        random.shuffle(found)
        return web.json_response(found[:40])

    async def local_filebox(self, request):
        """The notch's file box: files dropped on it are kept in Documents/Musiplex File Box
        (music files go to Floaters, so they show up in Musiplex)."""
        if request.method == "POST":
            if not self.local(request, write=True):
                return web.Response(status=403)
            reader = await request.multipart()
            saved = []
            async for part in reader:
                name = os.path.basename(part.filename or "")
                if not name:
                    continue
                folder = FLOATERS if Path(name).suffix.lower() in AUDIO else FILEBOX
                folder.mkdir(parents=True, exist_ok=True)
                target = folder / name
                stem, n = target.stem, 1
                while target.exists():
                    target = folder / f"{stem} ({n}){target.suffix}"
                    n += 1
                with open(target, "wb") as f:
                    while chunk := await part.read_chunk(1 << 20):
                        f.write(chunk)
                saved.append(target.name)
            return web.json_response({"saved": saved})
        if request.method == "DELETE":
            if not self.local(request, write=True):
                return web.Response(status=403)
            name = os.path.basename(request.query.get("name", ""))
            if name and (FILEBOX / name).is_file():
                (FILEBOX / name).unlink()
            return web.json_response({"ok": True})
        if not self.local(request):
            return web.Response(status=403)
        if request.query.get("name"):
            path = FILEBOX / os.path.basename(request.query["name"])
            return web.FileResponse(path) if path.is_file() else web.Response(status=404)
        items = []
        if FILEBOX.exists():
            for p in sorted(FILEBOX.iterdir(), key=lambda p: p.stat().st_mtime, reverse=True):
                if p.is_file() and not p.name.startswith("."):
                    items.append({"name": p.name, "size": p.stat().st_size})
        return web.json_response({"path": str(FILEBOX), "files": items})

    async def local_open(self, request):
        """Opens the Floaters or File Box folder in Explorer / the file manager."""
        if not self.local(request, write=True):
            return web.Response(status=403)
        what = (await request.json()).get("what")
        folder = {"floaters": FLOATERS, "filebox": FILEBOX}.get(what)
        if folder is None:
            return web.Response(status=400)
        folder.mkdir(parents=True, exist_ok=True)
        try:
            if WINDOWS:
                os.startfile(str(folder))   # type: ignore[attr-defined]
            else:
                subprocess.Popen(["xdg-open", str(folder)])
        except Exception:
            return web.json_response({"ok": False})
        return web.json_response({"ok": True})

    @staticmethod
    def _newer(a: str, b: str) -> bool:
        """True when version a is newer than b ("2.5" > "2.4.1")."""
        def parts(v):
            return [int(x) for x in "".join(ch for ch in v if ch.isdigit() or ch == ".").split(".") if x]
        return parts(a) > parts(b)

    async def local_update(self, request):
        """Updates from GitHub. GET: is there a newer release? POST: download and install it
        (Linux: unpack and run its install.sh, which updates Musiplex and Workload's window;
        Windows: open the new installer). Only GitHub is contacted; nothing about you is sent."""
        if request.method == "POST":
            if not self.local(request, write=True):
                return web.Response(status=403)
        elif not self.local(request):
            return web.Response(status=403)
        try:
            async with self.client.get(RELEASES, headers={"Accept": "application/vnd.github+json",
                                                          "User-Agent": "Musiplex-Updater"}) as r:
                rel = await r.json(content_type=None)
        except Exception:
            return web.json_response({"current": VERSION, "error": "Couldn't reach GitHub."})
        latest = str(rel.get("tag_name") or "").lstrip("v")
        want = "-Windows-Setup.exe" if WINDOWS else "-Linux.tar.gz"
        asset = next((a for a in rel.get("assets") or [] if str(a.get("name", "")).endswith(want)), None)
        info = {"current": VERSION, "latest": latest, "newer": bool(latest) and self._newer(latest, VERSION),
                "page": rel.get("html_url"), "asset": asset and asset.get("name")}
        if request.method != "POST":
            return web.json_response(info)
        if not info["newer"] or not asset:
            return web.json_response({**info, "error": "Already up to date."})
        import tempfile
        folder = Path(tempfile.mkdtemp(prefix="musiplex-update-"))
        target = folder / Path(asset["name"]).name
        try:
            if not str(asset.get("browser_download_url")).startswith("https://github.com/Mozaix/Musiplex/releases/download/"):
                raise RuntimeError("it isn't on Musiplex's page")
            seen = hashlib.sha256()
            async with self.client.get(asset["browser_download_url"], headers={"User-Agent": "Musiplex-Updater"}) as r:
                if r.status != 200:
                    raise RuntimeError(f"HTTP {r.status}")
                with open(target, "wb") as f:
                    async for chunk in r.content.iter_chunked(1 << 20):
                        f.write(chunk)
                        seen.update(chunk)
            # GitHub lists each file's fingerprint: a damaged or swapped download isn't opened (4.2).
            if (want := str(asset.get("digest") or "")).startswith("sha256:") and not secrets.compare_digest(want[7:].lower(), seen.hexdigest()):
                target.unlink()
                raise RuntimeError("it doesn't match what GitHub listed")
        except Exception as e:
            return web.json_response({**info, "error": f"Download failed ({e})."})
        if WINDOWS:
            os.startfile(str(target))      # the installer closes Musiplex and puts the new one in place
            return web.json_response({**info, "started": True})
        import tarfile
        with tarfile.open(target) as tar:
            # Only plain files and folders, inside the update folder (no links, no absolute or ../ paths).
            safe = [m for m in tar.getmembers() if (m.isfile() or m.isdir())
                    and not (m.name.startswith("/") or ".." in Path(m.name).parts)]
            if hasattr(tarfile, "data_filter"):
                tar.extractall(folder, members=safe, filter="data")
            else:
                tar.extractall(folder, members=safe)
        # (With or without a folder of its own around it.)
        root = next((p for p in [folder, *folder.iterdir()] if (p / "Linux" / "install.sh").exists()), None)
        if root is None:
            return web.json_response({**info, "error": "The download didn't contain the installer."})
        script = root / "Linux" / "install.sh"
        script.chmod(0o755)
        # Run it outside this service, so restarting the service doesn't stop the update.
        cmd = ["systemd-run", "--user", "--collect", "--unit", f"musiplex-update-{int(time.time())}",
               "/usr/bin/env", "bash", str(script)]
        try:
            subprocess.Popen(cmd, cwd=str(root), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except FileNotFoundError:
            subprocess.Popen(["bash", str(script)], cwd=str(root), start_new_session=True,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        return web.json_response({**info, "started": True})

    async def local_volume(self, request):
        """This computer's volume (0…1, 1 = 100 %) and whether it's going to headphones, for
        the ear under the volume bar. v is null when it can't be read."""
        if not self.local(request):
            return web.Response(status=403)
        cached = getattr(self, "_volume_cache", None)
        if cached and now() - cached[0] < 1:
            return web.json_response(cached[1])
        try:
            out = await asyncio.get_running_loop().run_in_executor(
                None, windows_sound_output if WINDOWS else linux_sound_output)
        except Exception:
            out = None
        out = out or {"v": None, "phones": False, "builtin": False}
        self._volume_cache = (now(), out)
        return web.json_response(out)

    async def local_battery(self, request):
        """Battery for the notch: percent, and whether it's charging."""
        if not self.local(request):
            return web.Response(status=403)
        out = {"percent": None, "charging": None, "plugged": None}
        try:
            if WINDOWS:
                import ctypes

                class Power(ctypes.Structure):
                    _fields_ = [("ac", ctypes.c_byte), ("flag", ctypes.c_byte), ("percent", ctypes.c_byte),
                                ("saver", ctypes.c_byte), ("life", ctypes.c_ulong), ("full", ctypes.c_ulong)]
                p = Power()
                if ctypes.windll.kernel32.GetSystemPowerStatus(ctypes.byref(p)) and p.percent != -1 and (p.flag & 128) == 0:
                    out = {"percent": int(p.percent) & 0xFF, "charging": bool(p.flag & 8), "plugged": p.ac == 1}
            else:
                for b in sorted(Path("/sys/class/power_supply").glob("BAT*")):
                    status = (b / "status").read_text().strip()
                    out = {"percent": int((b / "capacity").read_text().strip()), "charging": status == "Charging",
                           "plugged": status in ("Charging", "Full", "Not charging")}
                    break
        except Exception:
            pass
        return web.json_response(out)

    def remote_view(self):
        r = self.remote
        st = self.mac_state if self.mac_ws is not None else None
        if st is not None:                 # live from the Mac link: changes show at once
            q, i = st.get("queue") or [], st.get("index") or 0
            mt = self.mac_tracks.get(q[i]) if 0 <= i < len(q) else None
            if not mt:
                return None
            t = {k: mt.get(k) for k in ("title", "artist", "album", "duration")}
            t["isPlaying"] = bool(st.get("isPlaying"))
            t["position"] = (st.get("position") or 0) + (now() - self.mac_state_at if t["isPlaying"] else 0)
        else:
            if not r or now() - r["at"] > 20 or not r.get("track"):
                return None
            t = dict(r["track"])
            if t.get("isPlaying"):
                t["position"] = (t.get("position") or 0) + now() - r["at"]
        key = (str(t.get("title", "")).lower(), str(t.get("artist", "")).lower())
        mine = next((x for x in self.library.tracks if (x["title"].lower(), x["artist"].lower()) == key), None)
        t["artID"] = mine["id"] if mine and (self.library.art_dir / f"{mine['id']}.jpg").exists() else None
        t["from"] = r.get("name") or "Mac"
        return t

    async def linked_nowplaying(self, request):
        """A linked Mac reports what it's playing; gets back buttons pressed for it in the window."""
        if not self.authorized(request):
            return web.Response(status=401)
        try:
            body = await request.json()
        except ValueError:
            return web.Response(status=400)
        track = body.get("track") if isinstance(body.get("track"), dict) else None
        self.remote = {"name": str(body.get("name") or "Mac")[:80], "track": track, "at": now()}
        lead = body.get("leader")
        if isinstance(lead, dict) and isinstance(lead.get("token"), str) and lead["token"]:
            leader = {"token": lead["token"], "host": request.remote,
                      "http": int(lead.get("http") or 7860), "ws": int(lead.get("ws") or 7861)}
            if leader != self.leader:
                self.leader = leader
                self.cfg["leader"] = leader
                Library._save(self.cfg_file, self.cfg)
            self.leader_at = now()
        commands, self.remote_commands = self.remote_commands, []
        return web.json_response({"commands": commands})

    async def local_songs(self, request):
        if not self.local(request):
            return web.Response(status=403)
        return web.json_response([[t["id"], t["title"], t["artist"]] for t in self.library.tracks])

    async def local_art(self, request):
        if not self.local(request):
            return web.Response(status=403)
        tid = "".join(ch for ch in request.match_info["id"] if ch in "0123456789abcdef")
        path = self.library.art_dir / f"{tid}.jpg"
        return web.FileResponse(path, headers={"Content-Type": "image/jpeg"}) if path.exists() else web.Response(status=404)

    async def local_cmd(self, request):
        if not self.local(request, write=True):
            return web.Response(status=403)
        try:
            command = await request.json()
        except ValueError:
            return web.Response(status=400)
        if command.get("action") not in ("play", "toggle", "next", "prev", "surprise", "pause", "resume"):
            return web.Response(status=400)
        if command.get("target") == "remote" and self.mac_ws is not None:   # straight to the Mac, at once
            if command["action"] == "play":
                ids, i = command.get("ids") or [], command.get("index") or 0
                t = self.library.by_id.get(ids[i]) if 0 <= i < len(ids) else None
                mac_id = self.mac_keys.get(song_key(t["title"], t["artist"])) if t else None
                if not mac_id:
                    return web.Response(status=404)
                command = {"action": "play", "ids": [mac_id], "index": 0}
            else:
                command = {"action": command["action"]}
            try:
                await self.mac_ws.send_str(json.dumps({"type": "command", "command": command}))
                return web.json_response({"ok": True})
            except (ClientError, ConnectionResetError, RuntimeError):
                pass                                  # fall back to the next report
        if command.get("target") == "remote":         # a button for the linked Mac
            if command["action"] == "play":
                ids, i = command.get("ids") or [], command.get("index") or 0
                t = self.library.by_id.get(ids[i]) if 0 <= i < len(ids) else None
                if not t:
                    return web.Response(status=400)
                command = {"action": "play", "title": t["title"], "artist": t["artist"]}
            self.remote_commands = (self.remote_commands + [{k: command[k] for k in ("action", "title", "artist") if k in command}])[-10:]
            return web.json_response({"ok": True})
        self.session.perform(command)
        return web.json_response({"ok": True})

    # ---- WebSocket

    async def socket(self, request):
        # No app-level ping: a locked iPhone can't answer one and would be dropped. watch_link
        # checks the link at the system level instead.
        if not self.cloud and not self.trusted_page(request.headers.get("Origin")):
            return web.Response(status=403)          # another website, in the browser of someone at home (4.4.1)
        ws = web.WebSocketResponse(max_msg_size=8 << 20)
        await ws.prepare(request)
        link = watch_link(request.transport)
        if self.leader_live():
            try:
                up = await self.client.ws_connect(f"ws://{self.leader['host']}:{self.leader['ws']}/",
                                                  heartbeat=30, max_msg_size=8 << 20)
            except (ClientError, asyncio.TimeoutError, OSError):
                up = None
            if up is not None:
                await self.relay(ws, up, request.remote or "")
                return ws
        self.clients[ws] = {"authed": False, "deviceID": "", "name": "iPhone", "kind": "iphone",
                            "address": request.remote or ""}
        try:
            async for msg in ws:
                if msg.type != WSMsgType.TEXT:
                    continue
                try:
                    m = json.loads(msg.data)
                except ValueError:
                    continue
                await self.handle(ws, m)
        finally:
            client = self.clients.pop(ws, None)
            if client and client["authed"]:
                self.device_left(client, lost=link["lost"])
        return ws

    async def mac_link(self):
        """While the linked Mac is on: a live connection to it, so the window shows its song
        the moment it changes and its buttons act at once (no waiting for the next report)."""
        while True:
            if not self.leader_live():
                await asyncio.sleep(2)
                continue
            lead = self.leader
            try:
                await self.load_mac_catalog(lead)
                ws = await self.client.ws_connect(f"ws://{lead['host']}:{lead['ws']}/", heartbeat=30,
                                                  max_msg_size=16 << 20)
                await ws.send_str(json.dumps({"type": "hello", "token": lead["token"], "kind": "server",
                                              "deviceID": self.server_id, "name": self.name}))
                told = False                  # our Focus goes over once, after the Mac's has come in
                async for msg in ws:
                    if msg.type != WSMsgType.TEXT:
                        continue
                    m = json.loads(msg.data)
                    kind = m.get("type")
                    if kind in ("welcome", "state", "promoted") and m.get("state"):
                        self.mac_ws = ws
                        self.mac_state, self.mac_state_at = m["state"], now()
                    elif kind == "focus":
                        ours = self.take_mac_focus(m.get("text"))
                        if ours and not told:
                            await self.send(ws, {"type": "focus", "text": self.focus.json()})
                        told = True
                    elif kind == "tick" and self.mac_state is not None:
                        self.mac_state["position"] = m.get("position") or 0
                        self.mac_state["isPlaying"] = bool(m.get("isPlaying"))
                        self.mac_state_at = now()
                    elif kind == "library":
                        await self.load_mac_catalog(lead)
                    elif kind == "denied":
                        break
            except (ClientError, asyncio.TimeoutError, OSError, ValueError):
                pass
            self.mac_ws, self.mac_state = None, None
            await asyncio.sleep(3)

    def take_mac_focus(self, text) -> bool:
        """The linked Mac's Focus (it has checked who may turn it off). True: ours is newer."""
        try:
            return self.focus.receive(json.loads(text or ""), "mac", trusted=True)
        except (TypeError, ValueError):
            return False

    async def load_mac_catalog(self, lead):
        async with self.client.get(f"http://{lead['host']}:{lead['http']}/catalog?t={lead['token']}") as r:
            cat = await r.json(content_type=None)
        tracks = cat.get("tracks") or []
        self.mac_tracks = {t["id"]: t for t in tracks}
        self.mac_keys = {song_key(t.get("title", ""), t.get("artist", "")): t["id"] for t in tracks}

    async def relay(self, ws, up, address=""):
        """Chain: this phone talks to the linked Mac through here. Its hello is let in with
        this server's PIN or key (or the Mac's), and passed on with the Mac's key."""
        async def from_phone():
            async for msg in ws:
                if msg.type != WSMsgType.TEXT:
                    continue
                data = msg.data
                try:
                    m = json.loads(data)
                except ValueError:
                    continue
                if m.get("type") == "hello":
                    if not (self.known_token(m.get("token")) or self.pin_ok(m.get("pin"), address)):
                        await self.send(ws, {"type": "denied"})
                        return
                    m["token"] = self.leader["token"]
                    m.pop("pin", None)
                    data = json.dumps(m)
                await up.send_str(data)

        async def from_mac():
            async for msg in up:
                if msg.type == WSMsgType.TEXT:
                    await ws.send_str(msg.data)

        tasks = [asyncio.ensure_future(from_phone()), asyncio.ensure_future(from_mac())]
        try:
            await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        finally:
            for t in tasks:
                t.cancel()
            await up.close()
            await ws.close()

    def device_left(self, client, lost=False):
        """A device went away. If it was playing the music, pause. If a phone dropped off the network while
        something else plays, it gets a few minutes to come back (4.4.1): Wi-Fi drops all the time."""
        self.broadcast({"type": "devices", "devices": self.devices()})
        if client.get("kind") in PANEL_KINDS:
            return              # a Mac or mini player that only watches (3.3.8): never pauses anything
        s = self.session.state
        speaker = s["activeDevice"] == client["deviceID"]
        if speaker:
            others = sorted(self.phones(), key=lambda c: bool(c.get("standby")))   # a phone before a Mac on standby
            if others:
                s["activeDevice"] = others[0]["deviceID"]
            if s["isPlaying"]:
                self.session.perform({"action": "pause"})
            self.state_changed()
        elif lost and s["isPlaying"] and client.get("kind") in CARRIED:
            self.back_home(client["deviceID"])
            self.away[client["deviceID"]] = asyncio.ensure_future(self.left_home(client))

    def back_home(self, device):
        task = self.away.pop(device, None)
        if task:
            task.cancel()

    async def left_home(self, client, every=15):
        """You left with your phone and the music at home plays on: pause it, once the phone has been away for
        a few minutes. Not while someone else's phone is here, not when a phone used the player since, and
        never the music on a device you carry."""
        here = started = time.monotonic()
        s = self.session.state
        try:
            while s["isPlaying"]:
                if not self.cloud and self.is_lan(client.get("address")) and await knock(client["address"]):
                    here = time.monotonic()
                if time.monotonic() - here >= AWAY:
                    speaker = next((c for c in self.phones() if c["deviceID"] == s["activeDevice"]), None)
                    if s["isPlaying"] and self.used_at < started and not (speaker and speaker["kind"] in CARRIED) \
                            and not any(c["kind"] in CARRIED for c in self.phones()):
                        self.session.perform({"action": "pause"})
                        self.state_changed()
                    return
                await asyncio.sleep(every)
        finally:
            if self.away.get(client["deviceID"]) is asyncio.current_task():
                del self.away[client["deviceID"]]

    # The home server is for devices at home and on Tailscale (4.4.1). When a router lets the internet through to its
    # ports by mistake, nobody from there gets an answer. (MUSIPLEX_ALLOW_INTERNET=1: for a network where every
    # device has an address on the internet.) An online server has the front door for that, with sign-ins.

    def from_home(self, address) -> bool:
        try:
            ip = ipaddress.ip_address((address or "").split("%")[0])
        except ValueError:
            return False
        ip = getattr(ip, "ipv4_mapped", None) or ip
        if not ip.is_global or os.environ.get("MUSIPLEX_ALLOW_INTERNET") == "1":
            return True
        return ip.version == 4 and any(ip in ipaddress.ip_network(f"{mine}/22", strict=False) for mine in self.addresses())

    def trusted_page(self, origin) -> bool:
        """Musiplex's own pages come from a file (Android) or a computer at home. The apps say nothing."""
        if not origin or origin in ("null", "file://"):
            return True
        try:
            host = (urllib.parse.urlsplit(origin).hostname or "").lower()
        except ValueError:
            return False
        try:
            return self.from_home(str(ipaddress.ip_address(host)))
        except ValueError:
            return bool(host) and (host == "localhost" or "." not in host or host.endswith((".local", ".ts.net")))

    @staticmethod
    def is_lan(address) -> bool:
        try:
            ip = ipaddress.ip_address(address or "")
        except ValueError:
            return False
        ip = getattr(ip, "ipv4_mapped", None) or ip
        return ip.version == 4 and any(ip in ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"))

    async def handle(self, ws, m: dict):
        client = self.clients.get(ws)
        if client is None:
            return
        kind = m.get("type")
        if kind == "hello":
            if not self.known_token(m.get("token")) and not self.pin_ok(m.get("pin"), client.get("address")):
                await self.send(ws, {"type": "denied"})
                return
            device = m.get("deviceID") or str(uuid.uuid4())
            for other, c in list(self.clients.items()):   # a device reconnecting replaces its old link
                if other is not ws and c["deviceID"] == device:
                    self.clients.pop(other, None)
                    asyncio.ensure_future(other.close())
            client.update(authed=True, deviceID=device, name=m.get("name") or "iPhone", kind=m.get("kind") or "iphone")
            self.back_home(device)
            s = self.session.state
            speakers = {c["deviceID"]: c for c in self.phones()}
            idle_mac = s["activeDevice"] in speakers and speakers[s["activeDevice"]].get("standby") and not s["isPlaying"]
            if client["kind"] not in PANEL_KINDS and (s["activeDevice"] not in speakers or idle_mac):
                s["activeDevice"] = device          # no speakers here (or only a Mac on standby, silent): this device plays
            hosts = [] if self.cloud else [h for h in [self.tailscale_ip()] if h]
            await self.send(ws, {"type": "welcome", "token": self.token, "name": self.name, "noSpeaker": True,
                                 "state": self.session.snapshot(), "devices": self.devices(), "hosts": hosts})
            await self.send(ws, {"type": "focus", "text": self.focus.json()})
            self.broadcast({"type": "devices", "devices": self.devices()})
            return
        if not client["authed"]:
            return
        source = m.get("source") or client["name"]
        if kind == "quiet":
            client["quiet"] = m.get("seq") == 1
            return
        if kind == "standby":
            # A Mac signed in to Musiplex Online (3.3.8): listed under Play on, but it only plays the
            # sound when someone picks it. Answered, so the Mac knows this server can do it.
            client.update(kind="mac", standby=True)
            await self.send(ws, {"type": "standby"})
            self.broadcast({"type": "devices", "devices": self.devices()})
            return
        if kind == "split":
            # Split (3.3.8): the Macs on standby leave, so this device and the Mac each play their own music.
            for other, c in list(self.clients.items()):
                if other is not ws and c.get("standby"):
                    await self.send(other, {"type": "split", "name": client["name"]})
            return
        if kind == "command":
            seq = m.get("seq")
            if seq is not None:
                seen = self.seen_seqs.setdefault(client["deviceID"], [])
                if seq in seen:
                    return
                seen.append(seq)
                del seen[:-64]
            command = m.get("command") or {}
            if command.get("action") == "device" and command.get("text") not in {c["deviceID"] for c in self.phones()}:
                return
            if client.get("kind") in CARRIED:
                self.used_at = time.monotonic()
            self.session.perform(command)
        elif kind == "playlist":
            self.library.edit_playlist(m.get("text"), m.get("name"), m.get("ids"), m.get("removeIDs"), source)
            self.settle_floaters(m.get("ids") or [])
            self.broadcast({"type": "library"})
        elif kind == "focus":
            try:
                raw = json.loads(m.get("text") or "")
            except (TypeError, ValueError):
                return
            if self.focus.receive(raw, client["deviceID"]):
                await self.send(ws, {"type": "focus", "text": self.focus.json()})
        elif kind == "deletePlaylist":
            self.library.delete_playlist(m.get("text"), source)
            self.broadcast({"type": "library"})
        elif kind == "reorderPlaylists":
            self.library.reorder(m.get("ids") or [])
            self.broadcast({"type": "library"})
        elif kind == "revert":
            try:
                self.library.revert(int(m.get("text") or 0), source)
            except ValueError:
                return
            self.broadcast({"type": "library"})
        elif kind == "lastfm":              # its Settings card (4.2); the answer goes only to that device
            try:
                ask = json.loads(m.get("text") or "{}")
            except (TypeError, ValueError):
                return
            if isinstance(ask, dict):
                await self.send(ws, {"type": "lastfm", "text": json.dumps(await self.lastfm.ask(ask))})
        elif kind == "editTrack":
            try:
                change = json.loads(m.get("text") or "")
            except (TypeError, ValueError):
                return
            ids = m.get("ids") or []
            if ids and self.library.edit(str(ids[0]), change):
                self.broadcast({"type": "library"})
        # "taste", "exportPlaylist" and Bluetooth "fetch" are Mac-only: ignored here.

    # ---- Send My Library (3.3.5): this computer's songs and playlists to Musiplex Online, like the Mac

    def online_rel(self, path: str) -> str | None:
        """Where a song goes on the online server: its place inside the first music folder, or inside
        another one under that folder's name (the same as the Mac)."""
        roots = sorted((str(r) for r in self.library.roots), key=len, reverse=True)
        root = next((r for r in roots if path.startswith(r.rstrip(os.sep) + os.sep)), None)
        if root is None:
            return None
        rel = Path(path).relative_to(root).as_posix()
        if root != str(self.library.roots[0]):
            rel = Path(root).name + "/" + rel
        return unicodedata.normalize("NFC", rel)

    def online_state(self) -> dict:
        o = self.cfg.get("online") or {}
        st = getattr(self, "sending", None) or {}
        return {"origin": o.get("origin"), "keep": bool(o.get("keep")), "lastRun": o.get("lastRun"),
                "running": bool(st.get("running")), "sent": st.get("sent", 0), "toSend": st.get("toSend", 0),
                "status": st.get("status", "")}

    async def local_online(self, request):
        """Settings › Musiplex Online on this computer: send this library to your online account."""
        if not self.local(request, write=request.method == "POST"):
            return web.Response(status=403)
        if request.method == "POST":
            body = await request.json()
            o = self.cfg.setdefault("online", {})
            if body.get("forget"):
                self.cfg.pop("online", None)
                self.sending = {"stop": True}
            if isinstance(body.get("origin"), str) and isinstance(body.get("token"), str):
                if not body["origin"].startswith(("https://", "http://")):
                    return web.json_response({"error": "That isn't a Musiplex Online address."}, status=400)
                o.update(origin=body["origin"].rstrip("/"), token=self.seal(body["token"]))
            if "keep" in body:
                o["keep"] = bool(body["keep"])
            Library._save(self.cfg_file, self.cfg)
            if body.get("stop") and getattr(self, "sending", None):
                self.sending["stop"] = True
            if body.get("send") and not (getattr(self, "sending", None) or {}).get("running"):
                asyncio.ensure_future(self.send_library())
        return web.json_response(self.online_state())

    async def send_library(self):
        """Every song the server doesn't have yet (one at a time), then the playlists."""
        o = self.cfg.get("online") or {}
        origin, token = o.get("origin"), self.unseal(o.get("token"))
        st = self.sending = {"running": True, "sent": 0, "toSend": 0, "status": "Checking what's there already…"}
        if not origin or not token:
            st.update(running=False, status="Sign in to Musiplex Online first.")
            return
        timeout = ClientTimeout(total=None, connect=15, sock_read=120)
        try:
            # The key goes in a header (4.4.1), so it isn't in anyone's log.
            async with ClientSession(timeout=timeout, headers={"Authorization": f"Bearer {token}"}) as http:
                async with http.get(f"{origin}/library/files") as r:
                    if r.status == 401:
                        st.update(status="Signed out. Sign in to Musiplex Online again.")
                        return
                    if r.status != 200:
                        st.update(status=f"The server didn't answer properly ({r.status}). Try again later.")
                        return
                    have = {unicodedata.normalize("NFC", f["path"]): f["size"]
                            for f in (await r.json(content_type=None)).get("files", [])}
                missing, seen = [], set()
                for path in list(self.library.paths.values()):
                    rel = self.online_rel(path)
                    if not rel or rel in seen:
                        continue
                    seen.add(rel)
                    try:
                        size = os.path.getsize(path)
                    except OSError:
                        continue
                    if have.get(rel) != size:
                        missing.append((path, rel, size))
                st["toSend"] = len(missing)
                failed = 0
                for path, rel, size in missing:
                    if st.get("stop"):
                        st.update(status=f"Stopped. {st['sent']} sent.")
                        return
                    st["status"] = f"Sending {st['sent'] + 1} of {len(missing)}: {Path(rel).stem}"
                    try:
                        with open(path, "rb") as f:
                            async with http.post(f"{origin}/library/add", params={"path": rel}, data=f,
                                                 headers={"Content-Type": "application/octet-stream"}) as r:
                                if r.status == 200:
                                    st["sent"] += 1
                                elif r.status == 401:
                                    st.update(status="Signed out. Sign in to Musiplex Online again.")
                                    return
                                elif r.status == 507:
                                    st.update(status=((await r.json(content_type=None)).get("error") or "The server is full.")
                                              + f" {st['sent']} sent.")
                                    return
                                else:
                                    failed += 1
                    except (OSError, ClientError, asyncio.TimeoutError):
                        failed += 1
                sent_lists = await self.send_playlists(http, origin, token)
                also = f" and your {sent_lists} playlist{'s' if sent_lists != 1 else ''}" if sent_lists else ""
                if not missing:
                    st["status"] = f"Everything's there{', with your ' + str(sent_lists) + ' playlist' + ('s' if sent_lists != 1 else '') if sent_lists else ''}."
                elif failed:
                    st["status"] = f"Sent {st['sent']}{also}. {failed} didn't go: they'll be tried again next time."
                else:
                    st["status"] = f"Sent {st['sent']} song{'s' if st['sent'] != 1 else ''}{also}."
                o["lastRun"] = now()
                Library._save(self.cfg_file, self.cfg)
        except (OSError, ClientError, asyncio.TimeoutError, ValueError):
            st["status"] = "Couldn't reach Musiplex Online. Check your internet."
        finally:
            st["running"] = False

    def playlists_for_online(self) -> list[dict]:
        links = (self.cfg.get("online") or {}).get("links") or {}
        out = []
        for p in self.library.playlists:
            item = {"name": p["name"],
                    "paths": [r for r in (self.online_rel(self.library.paths[i]) for i in p["trackIDs"]
                                          if i in self.library.paths) if r]}
            link = links.get(p["id"], "")
            if link.startswith("id:"):
                item["id"] = link[3:]
            else:
                item["key"] = link[4:] if link.startswith("key:") else p["id"]
            out.append(item)
        return out

    async def send_playlists(self, http, origin, token, again=True):
        """Your playlists to Musiplex Online; the changes made on your other devices come back and
        are made here too (3.3.6). How many were sent, or None if it didn't work."""
        o = self.cfg.setdefault("online", {})
        o.setdefault("computer", str(uuid.uuid4()))
        lists = self.playlists_for_online()
        body = {"source": socket.gethostname().split(".")[0] or self.name, "computer": o["computer"], "playlists": lists}
        details = {}                        # each song's genre (4.1.1), when it isn't in the file: the server can't tell
        for t in self.library.tracks:
            rel = self.online_rel(self.library.paths[t["id"]]) if t.get("noGenre") and t.get("genre") else None
            if rel:
                details[rel] = {k: t[k] for k in ("genre", "energy") if k in t}
        if details and song_sense.stamp(details) != getattr(self, "details_sent", ""):
            body["details"] = details
        async with http.post(f"{origin}/library/playlists", headers={"Authorization": f"Bearer {token}"}, json=body) as r:
            if r.status != 200:
                return None
            answer = await r.json(content_type=None)
        self.details_sent = song_sense.stamp(details)
        if again and self.apply_online(answer.get("changes") or []):
            await self.send_playlists(http, origin, token, again=False)
        return len(lists)

    def apply_online(self, changes: list) -> int:
        """Changes from your other devices: songs added and removed, new playlists, new names."""
        if not changes:
            return 0
        o = self.cfg.setdefault("online", {})
        links = o.setdefault("links", {})
        by_rel = {}
        for tid, path in self.library.paths.items():
            rel = self.online_rel(path)
            if rel:
                by_rel.setdefault(rel, tid)
        ids = lambda paths: [by_rel[x] for x in (unicodedata.normalize("NFC", str(y)) for y in paths or []) if x in by_rel]
        count = 0
        for item in changes:
            if not isinstance(item, dict) or not item.get("id"):
                continue
            oid, name, key = str(item["id"]), str(item.get("name") or "Playlist"), item.get("key")
            mine = next((k for k, v in links.items() if v == "id:" + oid), None)
            if mine is None and key:
                mine = next((k for k, v in links.items() if v == "key:" + key), None) or \
                       (key if self.library._find(key) else None)
            if item.get("new"):
                if mine is None:
                    mine = oid if oid.startswith("my-") and not self.library._find(oid) else f"my-{uuid.uuid4()}"
                    links[mine] = "id:" + oid
                self.library.edit_playlist(mine, name, ids(item.get("paths")), [], "Musiplex Online")
                count += 1
                continue
            if mine is None or not self.library._find(mine):
                continue
            current = self.library._find(mine)["name"]
            self.library.edit_playlist(mine, name if name != current else None, ids(item.get("add")),
                                       ids(item.get("remove")), "Musiplex Online")
            count += 1
        Library._save(self.cfg_file, self.cfg)
        if count:
            self.broadcast({"type": "library"})
        return count

    async def online_keeper(self):
        """With "Keep sending new songs and playlists" on: every 30 minutes."""
        while True:
            await asyncio.sleep(60)
            o = self.cfg.get("online") or {}
            if o.get("keep") and o.get("token") and now() - (o.get("lastRun") or 0) > 1800 \
                    and not (getattr(self, "sending", None) or {}).get("running"):
                await self.send_library()

    # ---- background jobs

    async def ticker(self):
        n = 0
        while True:
            await asyncio.sleep(3)
            n += 1
            playing = self.session.state["isPlaying"] and bool(self.phones())
            if playing:
                # A device on StandBy (4.5) saves its battery: every 30 seconds is enough for it.
                tick = {"type": "tick", "position": self.session.position(), "isPlaying": True}
                for ws, c in list(self.clients.items()):
                    if c["authed"] and (n % 10 == 0 or not c.get("quiet")):
                        asyncio.ensure_future(self.send(ws, tick))
            s = self.session.state
            spot = (self.session.current(), s["index"], len(s["queue"]), s["isPlaying"])
            if s["queue"] and (spot != self.saved_spot or playing and n % 20 == 0):
                self.saved_spot = spot
                Library._save(CONFIG / "playing.json", self.session.saved())
            if n % 20 == 0:
                self.stats.save()
                if self.lastfm.pending:
                    asyncio.ensure_future(self.lastfm.flush())
            if playing != self.awake:
                self.awake = playing
                if WINDOWS:                   # don't let the PC sleep while music plays
                    self.apply_awake()

    async def rescanner(self):
        """Quick check every 20 s (only new/changed files are read), so new Floaters show up fast."""
        self.rescan_now = asyncio.Event()
        while True:
            changed = await asyncio.get_running_loop().run_in_executor(None, self.library.scan)
            if changed:
                self.broadcast({"type": "library"})
            try:
                await asyncio.wait_for(self.rescan_now.wait(), 20)
            except asyncio.TimeoutError:
                pass
            self.rescan_now.clear()

    async def advertise(self):
        if AsyncZeroconf is None or self.cloud:
            return None
        ip = self.lan_ip()
        if not ip:
            return None
        # A name on the network has room for 63 bytes, and some computers' names are longer (4.5).
        short = lambda text: text.encode()[:63].decode(errors="ignore").strip()
        zc = None
        try:
            info = ServiceInfo("_musiplex._tcp.local.", f"{short(self.name) or 'Musiplex'}._musiplex._tcp.local.",
                               addresses=[socket.inet_aton(ip)], port=self.ws_port,
                               properties={"ip": ip, "http": str(self.http_port), "ws": str(self.ws_port)},
                               server=f"{short(socket.gethostname().split('.')[0]) or 'musiplex'}.local.")
            zc = AsyncZeroconf(ip_version=IPVersion.V4Only)
            await zc.async_register_service(info)
            return zc
        except Exception as e:       # devices can still connect by address
            print(f"  not announced on the network: {type(e).__name__}: {e}", flush=True)
            if zc:
                await zc.async_close()
            return None

    async def run(self):
        self.client = ClientSession(timeout=ClientTimeout(total=None, connect=4, sock_read=30))
        @web.middleware
        async def home_only(request, handler):
            if not self.cloud and not self.from_home(request.remote):
                return web.Response(status=403)
            return await handler(request)
        http = web.Application(client_max_size=1 << 30, middlewares=[home_only])   # file box uploads

        async def allow_player(request, response):
            # /ping, artwork and songs may be read by the Musiplex page on other devices (its
            # Sound tab processes the music, which needs CORS). Everything else stays same-origin.
            if request.path == "/ping" or request.path.startswith(("/file/", "/art/")):
                response.headers["Access-Control-Allow-Origin"] = "*"
        http.on_response_prepare.append(allow_player)
        http.router.add_get("/ping", self.ping)
        http.router.add_get("/jam", self.jam)
        http.router.add_get("/jam/{rest:.*}", self.jam)
        http.router.add_post("/jam/add", self.jam)
        http.router.add_post("/jam/control", self.jam)
        http.router.add_post("/jam/play", self.jam)
        http.router.add_get("/catalog", self.catalog)
        http.router.add_get("/art/{id}", self.art)
        http.router.add_get("/stats", self.listening)
        http.router.add_get("/suggested", self.suggestions)
        http.router.add_get("/file/{name}", self.file)
        http.router.add_get("/pair", self.pair)
        http.router.add_get("/focus", self.focus_state)
        http.router.add_get("/floaters", self.floaters)
        http.router.add_get("/floater", self.floater)
        http.router.add_post("/floaters/add", self.floater_add)
        # The desktop window (this computer only).
        http.router.add_get("/", self.dashboard)
        http.router.add_get("/local/status", self.local_status)
        http.router.add_get("/local/songs", self.local_songs)
        http.router.add_get("/local/art/{id}", self.local_art)
        http.router.add_post("/local/cmd", self.local_cmd)
        http.router.add_get("/app", self.app_page)
        http.router.add_get("/workload", self.workload_page)
        http.router.add_get("/local/token", self.local_token)
        http.router.add_route("*", "/local/keys", self.local_keys)
        http.router.add_post("/local/ui", self.local_ui)
        http.router.add_route("*", "/local/focus", self.local_focus)
        http.router.add_get("/local/focus/apps", self.local_focus_apps)
        http.router.add_route("*", "/local/awake", self.local_awake)
        http.router.add_route("POST", "/local/browser", self.local_browser)
        http.router.add_get("/local/volume", self.local_volume)
        http.router.add_route("*", "/local/folders", self.local_folders)
        http.router.add_post("/local/floating", self.local_floating)
        http.router.add_get("/local/taste", self.local_taste)
        http.router.add_post("/local/genres", self.local_genres)
        http.router.add_get("/local/discover", self.local_discover)
        http.router.add_route("*", "/local/filebox", self.local_filebox)
        http.router.add_post("/local/open", self.local_open)
        http.router.add_get("/local/battery", self.local_battery)
        http.router.add_route("*", "/local/online", self.local_online)
        http.router.add_route("*", "/local/update", self.local_update)
        http.router.add_get("/library/files", self.library_files)
        http.router.add_post("/library/add", self.library_add)
        http.router.add_post("/library/playlists", self.library_playlists)
        try:                         # Workload's school tasks (shown in the notch calendar)
            if not self.cloud:
                import workload_tasks
                workload_tasks.install(http.router, self, CONFIG)
        except ImportError:
            pass
        http.router.add_post("/linked/nowplaying", self.linked_nowplaying)
        ws = web.Application(middlewares=[home_only])
        ws.router.add_get("/", self.socket)
        runners = []
        for app, port in ((http, self.http_port), (ws, self.ws_port)):
            runner = web.AppRunner(app, access_log=None)
            await runner.setup()
            await web.TCPSite(runner, "127.0.0.1" if self.cloud else "0.0.0.0", port).start()
            runners.append(runner)
        await asyncio.get_running_loop().run_in_executor(None, self.library.scan)
        self.session.restore(Library._load(CONFIG / "playing.json", {}))       # what was playing before a restart (4.4)
        zc = await self.advertise()
        print(f"Musiplex server '{self.name}' running", flush=True)
        print(f"  songs: {len(self.library.tracks)}  ·  PIN: {self.pin}", flush=True)
        print(f"  home network: {self.lan_ip()}  ·  Tailscale: {self.tailscale_ip() or 'off'}", flush=True)
        print(f"  ports: {self.http_port} (HTTP), {self.ws_port} (WebSocket)", flush=True)
        if self.stay_awake and not self.cloud:
            self.apply_awake()
        try:
            jobs = [self.ticker(), self.rescanner()] + ([] if self.cloud else [self.mac_link(), self.genre_finder(), self.focus.loop(),
                                                                               self.online_keeper()])
            if getattr(self, "toddle", None) is not None:
                jobs.append(self.toddle.loop(self.client))   # Toddle deadlines every 15 minutes
            await asyncio.gather(*jobs)
        finally:
            if zc:
                await zc.async_close()


DASHBOARD = r"""<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Musiplex</title>
<style>
:root{--bg:#f2ead9;--card:#fffaf0;--text:#20140b;--dim:#6f5f50;--line:#e0d3bd;--accent:#b8541f;--ok:#1fa66a}
@media (prefers-color-scheme:dark){:root{--bg:#1f1611;--card:#2f221a;--text:#fbf3e6;--dim:#b9ab99;--line:#48362a;--accent:#f2b23c;--ok:#3ccf8e}}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:14px/1.4 system-ui,-apple-system,"Segoe UI",Roboto,sans-serif}
main{max-width:760px;margin:0 auto;padding:20px 16px;display:grid;gap:14px}
header{display:flex;align-items:center;gap:10px}h1{font-size:20px;margin:0}
.dot{width:9px;height:9px;border-radius:50%;background:var(--ok)}.dot.off{background:#d04545}
.sub{color:var(--dim)}.card{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:16px}
.now{display:flex;gap:16px;align-items:center}.art{width:96px;height:96px;border-radius:10px;background:var(--line);object-fit:cover;flex:none}
.title{font-size:17px;font-weight:600}.bar{height:4px;background:var(--line);border-radius:2px;margin:10px 0 4px;overflow:hidden}
.bar i{display:block;height:100%;background:var(--accent);width:0}
.times{display:flex;justify-content:space-between;color:var(--dim);font-size:12px}
.controls{display:flex;gap:8px;margin-top:8px;flex-wrap:wrap}
button{font:inherit;border:1px solid var(--line);background:var(--card);color:var(--text);border-radius:999px;padding:7px 14px;cursor:pointer}
button.main{background:var(--accent);border-color:var(--accent);color:#fff;font-weight:600}button:hover{filter:brightness(1.08)}
.grid{display:grid;grid-template-columns:1fr 1fr;gap:14px}@media (max-width:600px){.grid{grid-template-columns:1fr}}
h2{font-size:13px;text-transform:uppercase;letter-spacing:.04em;color:var(--dim);margin:0 0 10px}
.row{display:flex;justify-content:space-between;gap:10px;padding:5px 0;border-bottom:1px solid var(--line)}.row:last-child{border:0}
code{font:13px ui-monospace,monospace}.pin{letter-spacing:.15em}
input{width:100%;font:inherit;padding:9px 12px;border-radius:10px;border:1px solid var(--line);background:var(--bg);color:var(--text)}
ul{list-style:none;margin:8px 0 0;padding:0;max-height:300px;overflow:auto}li{padding:7px 4px;border-bottom:1px solid var(--line);cursor:pointer;display:flex;justify-content:space-between;gap:10px}
li:hover{background:var(--bg)}li span{color:var(--dim);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.hint{color:var(--dim);font-size:12px;margin-top:8px}
</style></head><body><main>
<header><span class="dot" id="dot"></span><h1 id="name">Musiplex</h1><span class="sub" id="songs"></span></header>
<section class="card"><div class="now"><img class="art" id="art" alt="">
<div style="flex:1;min-width:0"><div class="sub" id="from" style="font-size:12px"></div><div class="title" id="title">Nothing playing</div><div class="sub" id="artist"></div>
<div class="bar"><i id="prog"></i></div><div class="times"><span id="pos"></span><span id="dur"></span></div>
<div class="controls"><button onclick="cmd('prev')">⏮</button><button class="main" id="toggle" onclick="cmd('toggle')">Play</button>
<button onclick="cmd('next')">⏭</button><button onclick="cmd('surprise')">✨ Surprise</button></div></div></div>
<div class="hint" id="speaker"></div></section>
<div class="grid">
<section class="card"><h2>Connect a device</h2>
<div class="row"><span>Home network</span><code id="lan">—</code></div>
<div class="row"><span>Tailscale</span><code id="ts">off</code></div>
<div class="row"><span>PIN</span><code class="pin" id="pin">••••••</code></div>
<div class="hint"><a href="#" id="reveal" style="color:var(--accent)">Show PIN</a></div></section>
<section class="card"><h2>Devices</h2><div id="devices" class="sub">None connected</div></section>
</div>
<section class="card"><h2>Floaters <span id="fcount"></span></h2><div class="sub"><code id="fpath"></code></div><ul id="floaters"></ul>
<div class="hint">Drop songs in this folder: they show up on your phone in a few seconds, and on your Mac within a minute.</div></section>
<section class="card"><h2>Songs</h2><input id="q" placeholder="Search songs or artists" autocomplete="off"><ul id="list"></ul></section>
</main><script>
const VERSION="__VERSION__";let st=null,remote=false,shown=null,songs=[],showPin=false,artId=null,base=0;
const $=id=>document.getElementById(id);
const fmt=s=>{s=Math.max(0,Math.floor(s||0));return Math.floor(s/60)+":"+String(s%60).padStart(2,"0")};
const esc=t=>String(t).replace(/[&<>"]/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;"}[c]));
async function cmd(action,extra){const body=Object.assign({action},extra||{});if(remote)body.target="remote";
  await fetch("/local/cmd",{method:"POST",headers:{"Content-Type":"application/json","X-Musiplex":"1"},body:JSON.stringify(body)});setTimeout(poll,150)}
async function poll(){
  try{const r=await fetch("/local/status");st=await r.json();if(st.version&&st.version!==VERSION){location.reload();return}base=performance.now();$("dot").className="dot"}catch(e){$("dot").className="dot off";$("songs").textContent="server not running";return}
  $("name").textContent=st.name;$("songs").textContent=st.songs.toLocaleString()+" songs";
  $("lan").textContent=st.lan||"—";$("ts").textContent=st.tailscale||"off";$("pin").textContent=showPin?st.pin:"••••••";
  const r=st.remote,own=st.current;remote=!!(r&&(!own||!st.state.isPlaying||!st.devices.length));
  const c=remote?r:own;shown=c;if(remote){st.state=Object.assign({},st.state,{isPlaying:r.isPlaying,position:r.position});st.hasArt=!!r.artID;c.id=r.artID}
  $("from").textContent=remote?"Playing on "+r.from:(own?"Playing here":"");
  $("title").textContent=c?c.title:"Nothing playing";$("artist").textContent=c?c.artist+" · "+c.album:"";
  if(c&&st.hasArt&&artId!==c.id){$("art").src="/local/art/"+c.id;artId=c.id}else if(!c||!st.hasArt){$("art").removeAttribute("src");artId=null}
  $("toggle").textContent=st.state.isPlaying?"Pause":"Play";
  $("devices").innerHTML=st.devices.length?st.devices.map(d=>'<div class="row"><span>'+esc(d.name)+'</span><span class="sub">'+esc(d.kind)+(d.id===st.state.activeDevice?" · speaker":"")+'</span></div>').join(""):"None connected";
  $("speaker").textContent=st.devices.length||remote?"":"This computer has no speaker of its own in Musiplex: open Musiplex on your phone and the sound plays there.";
  $("fcount").textContent="("+st.floaterCount+")";$("fpath").textContent=st.floatersPath;
  $("floaters").innerHTML=st.floaters.map(n=>"<li>"+esc(n)+"</li>").join("")||'<li class="sub">Empty</li>';
  if(songs.length!==st.songs)loadSongs();tick()}
function tick(){if(!st||!shown){$("pos").textContent=$("dur").textContent="";$("prog").style.width="0";return}const d=shown.duration||0;let p=st.state.position+(st.state.isPlaying?(performance.now()-base)/1000:0);p=Math.min(p,d);
  $("pos").textContent=fmt(p);$("dur").textContent=fmt(d);$("prog").style.width=(d?p/d*100:0)+"%"}
async function loadSongs(){songs=await (await fetch("/local/songs")).json();render()}
function render(){const q=$("q").value.trim().toLowerCase();const hits=(q?songs.filter(s=>(s[1]+" "+s[2]).toLowerCase().includes(q)):songs).slice(0,200);
  $("list").innerHTML=hits.map(s=>'<li data-id="'+s[0]+'">'+esc(s[1])+"<span>"+esc(s[2])+"</span></li>").join("")}
$("list").onclick=e=>{const li=e.target.closest("li");if(!li)return;const q=$("q").value.trim().toLowerCase();
  const ids=(q?songs.filter(s=>(s[1]+" "+s[2]).toLowerCase().includes(q)):songs).map(s=>s[0]);cmd("play",{ids,index:ids.indexOf(li.dataset.id)})};
$("q").oninput=render;$("reveal").onclick=e=>{e.preventDefault();showPin=!showPin;$("reveal").textContent=showPin?"Hide PIN":"Show PIN";poll()};
poll();setInterval(()=>{if(!document.hidden)poll()},1000);setInterval(tick,500);
</script></body></html>"""

DASHBOARD_VERSION = hashlib.sha256(DASHBOARD.encode()).hexdigest()[:12]


def build_parser():
    parser = argparse.ArgumentParser(description="Musiplex server for Linux and Windows")
    parser.add_argument("--music", action="append", help="music folder (repeatable); default ~/Music and ~/Documents/Songs")
    parser.add_argument("--name", help="name shown on your devices")
    parser.add_argument("--port-offset", type=int, default=int(os.environ.get("MUSIPLEX_PORT_OFFSET", "0")))
    parser.add_argument("--show-pin", action="store_true", help="print the pairing PIN and exit")
    parser.add_argument("--cloud", action="store_true", help="run behind Musiplex Online (musiplex_cloud.py)")
    return parser


def main():
    args = build_parser().parse_args()
    if args.show_pin:
        cfg = Library._load(CONFIG / "config.json", {})
        print(cfg.get("pin", "(start the server once first)"))
        return
    if mutagen is None:
        raise SystemExit("mutagen is missing: run install.sh")
    asyncio.run(Server(args).run())


if __name__ == "__main__":
    main()
