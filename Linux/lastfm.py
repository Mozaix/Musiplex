"""Last.fm for a Musiplex server (4.2): logs what you hear on any device that uses this server, like
the Mac app does for its own music. You bring your own free Last.fm API key; it, its secret and the
sign-in stay in one file only you can read, and are never sent to a phone or a web page.

A song counts once you've heard half of it, or 4 minutes. Without internet they wait and go later."""
import asyncio
import hashlib
import json
import os
import time

from aiohttp import ClientError, ClientSession, ClientTimeout

URL = "https://ws.audioscrobbler.com/2.0/"
LATER = (8, 11, 16, 29)          # Last.fm's own "try again later" answers


class LastFM:
    def __init__(self, file):
        self.file = file
        try:
            data = json.loads(file.read_text())
        except (OSError, ValueError):
            data = {}
        self.data = data if isinstance(data, dict) else {}
        self.pending = [p for p in self.data.get("pending") or [] if isinstance(p, dict)]
        self.token = None
        self.note = ""
        self.now = None              # the song Last.fm was told is playing
        self.busy = False

    @property
    def user(self):
        return self.data.get("user") if self.data.get("session") else None

    def save(self):
        self.data["pending"] = self.pending
        tmp = self.file.with_suffix(".tmp")
        tmp.unlink(missing_ok=True)
        with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as f:
            json.dump(self.data, f)
        tmp.replace(self.file)

    def status(self, **more):
        """What a device may know: never the key, secret or sign-in."""
        return {"user": self.user, "keys": bool(self.data.get("key") and self.data.get("secret")),
                "waiting": bool(self.token), "note": self.note, "left": len(self.pending), **more}

    async def ask(self, m: dict) -> dict:
        """A button in Settings on one of your devices."""
        do = m.get("do")
        if do == "keys":
            key, secret = (str(m.get(k) or "").strip() for k in ("key", "secret"))
            if not all(len(v) == 32 and v.isalnum() for v in (key, secret)):
                self.note = "A Last.fm key and secret have 32 letters and numbers each. Copy them again."
                return self.status()
            self.data.update(key=key, secret=secret)
            self.data.pop("session", None)
            self.note, self.token = "Saved. Now connect your account.", None
            self.save()
        elif do == "connect":
            r = await self.call({"method": "auth.getToken"})
            if not r.get("token"):
                self.note = "Last.fm didn't accept that key. Check it and try again." if r.get("error") in (10, 13, 26) else "Couldn't reach Last.fm. Try again in a moment."
                return self.status()
            self.token = str(r["token"])
            self.note = "Allow Musiplex on the Last.fm page, then come back and press Finish."
            return self.status(url=f"https://www.last.fm/api/auth/?api_key={self.data['key']}&token={self.token}")
        elif do == "finish" and self.token:
            r = await self.call({"method": "auth.getSession", "token": self.token})
            s = r.get("session")
            if not isinstance(s, dict) or not s.get("key"):
                self.note = "Not allowed yet. Press Yes on the Last.fm page, then Finish again."
                return self.status()
            self.data.update(session=str(s["key"]), user=str(s.get("name") or "you"))
            self.token, self.note = None, ""
            self.save()
        elif do == "disconnect":
            for k in ("session", "user", "key", "secret"):
                self.data.pop(k, None)
            self.pending, self.token, self.note = [], None, "Disconnected."
            self.save()
        return self.status()

    def playing(self, track):
        """The song on now, for your Last.fm page."""
        if not self.user or not track or self.now == track["id"]:
            return
        self.now = track["id"]
        asyncio.ensure_future(self.call({"method": "track.updateNowPlaying", **self.about(track)}, signed_in=True))

    def heard(self, track, seconds):
        d = track.get("duration") or 0
        if not self.user or d <= 30 or seconds < min(d / 2, 240):
            return
        self.pending = (self.pending + [{**self.about(track), "timestamp": str(int(time.time() - min(seconds, d)))}])[-500:]
        self.save()
        asyncio.ensure_future(self.flush())

    @staticmethod
    def about(t):
        out = {"artist": t.get("artist") or "", "track": t.get("title") or "", "album": t.get("album") or "",
               "duration": str(int(t.get("duration") or 0))}
        return {k: v for k, v in out.items() if v}

    async def flush(self):
        if self.busy or not self.user:
            return
        self.busy = True
        try:
            while self.pending and self.user:
                batch = self.pending[:50]
                r = await self.call({"method": "track.scrobble", **{f"{k}[{i}]": v for i, s in enumerate(batch) for k, v in s.items()}}, signed_in=True)
                if r.get("error") in LATER or not r:
                    return                       # offline: they wait here
                if r.get("error") in (4, 9, 14):  # you removed Musiplex on Last.fm
                    self.data.pop("session", None)
                    self.note = "Last.fm signed Musiplex out. Connect again to go on; nothing heard was lost."
                    self.save()
                    return
                self.pending = self.pending[len(batch):]
                self.save()
        finally:
            self.busy = False

    async def call(self, params, signed_in=False) -> dict:
        """{} when Last.fm can't be reached."""
        if not self.data.get("key") or not self.data.get("secret"):
            return {}
        p = {**params, "api_key": self.data["key"]}
        if signed_in:
            p["sk"] = self.data.get("session") or ""
        p["api_sig"] = hashlib.md5(("".join(k + p[k] for k in sorted(p)) + self.data["secret"]).encode()).hexdigest()
        p["format"] = "json"
        try:
            async with ClientSession(timeout=ClientTimeout(total=15)) as http, http.post(URL, data=p) as r:
                answer = await r.json(content_type=None)
                return answer if isinstance(answer, dict) else {}
        except (ClientError, OSError, ValueError, asyncio.TimeoutError):
            return {}
