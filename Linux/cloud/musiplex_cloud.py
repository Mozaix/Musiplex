#!/usr/bin/env python3
"""Musiplex Online: your own always-on Musiplex server with sign-in, for you and people you invite.

Each person gets their own Musiplex server (musiplex_server.py --cloud) with their own music,
playlists, history and mixes. This program sits in front of them all on one port:

- /account/...   sign in (name or email and password, or Google), create an account with an
                 invite, sign out, invites, password
- /ws            the live link (the same messages as at home), passed to that person's server
- /catalog, /art/<id>, /file/<name>, /floaters/add, /library/files, /library/add, /library/playlists
                 passed to that person's server, with their key swapped in
- /  and /app    the Musiplex player page, for any browser

Your devices only ever hold a sign-in key made here (one per device, so each can be signed out
on its own); the servers' own keys never leave this machine. Run it behind Caddy (HTTPS); see
Linux/cloud/README.md (a computer online) or Linux/cloud/ANDROID.md (an Android phone at home).

  python3 musiplex_cloud.py serve            run it (setup.sh makes it a service)
  python3 musiplex_cloud.py adduser NAME     make an account (asks for the password); the first is the owner
  python3 musiplex_cloud.py invite           an invite code for someone else
  python3 musiplex_cloud.py passwd NAME      change a password (signs out that person's devices)
  python3 musiplex_cloud.py deluser NAME     remove an account (their songs stay on disk until you delete them)
  python3 musiplex_cloud.py users            list accounts and how much space each uses
  python3 musiplex_cloud.py email NAME EMAIL lets NAME sign in with that Google account / email (- to clear)
  python3 musiplex_cloud.py address URL      this server's address, e.g. https://music.example.com
  python3 musiplex_cloud.py google           turn on "Continue with Google" (google off: turn it off)
  python3 musiplex_cloud.py pair             a code to add a backup server (see musiplex_pair.py)
  python3 musiplex_cloud.py join CODE        make this a backup of the server that showed CODE

Changes made with these commands while the server runs are picked up straight away.
"""

from __future__ import annotations

import argparse
import asyncio
import base64
import copy
import getpass
import html
import hashlib
import hmac
import ipaddress
import json
import os
import re
import secrets
import shutil
import signal
import sys
import time
import urllib.parse
from pathlib import Path

from aiohttp import ClientError, ClientSession, ClientTimeout, WSMsgType, web

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from musiplex_pair import Node, Pair, join_command, servers_command, tailscale_command, unpair_command, pair_command  # noqa: E402
SERVER = HERE.parent / "musiplex_server.py"
DATA = Path(os.environ.get("MUSIPLEX_CLOUD_DATA", Path.home() / "musiplex-cloud"))
NAME_RULE = re.compile(r"^[a-z0-9][a-z0-9_.-]{1,23}$")
GB = 1 << 30
DEFAULT_QUOTA = 20 * GB          # for invited people; the owner has none
SESSION_LIFE = 180 * 86400       # a device unused for six months is signed out
EMAIL_RULE = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")
APPS = ("web", "apple", "android")   # where a Google sign-in goes back to
GOOGLE_AUTH = os.environ.get("MUSIPLEX_GOOGLE_AUTH_URL", "https://accounts.google.com/o/oauth2/v2/auth")
GOOGLE_TOKEN = os.environ.get("MUSIPLEX_GOOGLE_TOKEN_URL", "https://oauth2.googleapis.com/token")
GOOGLE_ISSUERS = ("accounts.google.com", "https://accounts.google.com")
ONLINE_WINDOW = 150     # seconds: a device that asked anything this recently counts as on
PASSED = ("/catalog", "/art/", "/file/", "/stats", "/floaters/add", "/library/files", "/library/add", "/library/playlists")
CORS = {"Access-Control-Allow-Origin": "*",
        "Access-Control-Allow-Headers": "Content-Type, Authorization, Range, X-Musiplex",
        "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
        "Access-Control-Expose-Headers": "Content-Range, Content-Length"}
SECURITY = {"X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
            "X-Frame-Options": "DENY", "Server": "Musiplex", "X-Robots-Tag": "noindex, nofollow",
            "Content-Security-Policy": "object-src 'none'; base-uri 'none'; frame-ancestors 'none'",
            "Permissions-Policy": "camera=(), microphone=(self), geolocation=(), payment=(), usb=()"}
WAITING = 16            # live links from one address that haven't said who they are yet
KEEP_HEADERS = ("Content-Type", "Content-Length", "Content-Range", "Accept-Ranges", "Cache-Control",
                "ETag", "Last-Modified", "Content-Disposition", "Content-Encoding", "Vary")


def page_file() -> Path | None:
    for p in (HERE.parent.parent / "Client" / "musiplex.html", HERE.parent / "musiplex.html", HERE / "musiplex.html"):
        if p.is_file():
            return p
    return None


def now() -> float:
    return time.time()


def digest(token: str) -> str:
    return hashlib.sha256(token.encode()).hexdigest()


STRONG = {"n": 1 << 15, "p": 3}      # 4.2: six times the work for someone guessing (32 MB each try)


def hash_password(password: str, salt: bytes | None = None, strong: bool = True, n: int = 1 << 14, p: int = 1) -> dict:
    """strong=False: the way servers before 4.2 can read, while one is still paired with this one."""
    salt = salt or secrets.token_bytes(16)
    if strong:
        n, p = STRONG["n"], STRONG["p"]
    key = hashlib.scrypt(password.encode(), salt=salt, n=n, r=8, p=p, maxmem=128 << 20, dklen=32)
    return {"salt": salt.hex(), "hash": key.hex(), **({"n": n, "p": p} if (n, p) != (1 << 14, 1) else {})}


def password_ok(password: str, saved: dict) -> bool:
    try:
        n, p = int(saved.get("n", 1 << 14)), int(saved.get("p", 1))
        if not (1 << 14 <= n <= 1 << 17 and 1 <= p <= 8):
            return False
        key = hash_password(password, bytes.fromhex(saved["salt"]), strong=False, n=n, p=p)["hash"]
    except (KeyError, TypeError, ValueError):
        return False
    return hmac.compare_digest(key, saved.get("hash", ""))


DUMMY = hash_password("not anyone's password")     # so an unknown name takes as long as a wrong password


def b64(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def challenge(verifier: str) -> str:
    """PKCE: what a device sends first, from the secret it keeps until the end."""
    return b64(hashlib.sha256(verifier.encode()).digest())


def jwt_claims(token: str) -> dict:
    """The claims of an ID token that came straight from Google's token address over HTTPS
    (OpenID Connect 3.1.3.7: the TLS connection vouches for it, so no signature check)."""
    part = token.split(".")[1]
    claims = json.loads(base64.urlsafe_b64decode(part + "=" * (-len(part) % 4)))
    return claims if isinstance(claims, dict) else {}


def password_problem(password: str) -> str | None:
    if len(password) < 8:
        return "Use at least 8 characters for the password."
    if len(password) > 200:
        return "That password is too long."
    return None


def folder_size(path: Path) -> int:
    total = 0
    for dirpath, _, files in os.walk(path):
        for f in files:
            try:
                total += os.lstat(os.path.join(dirpath, f)).st_size
            except OSError:
                pass
    return total


# ---------------------------------------------------------------- accounts file


def readable_device(name: str) -> tuple[str, str | None]:
    """Before 3.3.7 a browser, or the Linux and Windows apps, named itself from its user-agent
    string ("X11", "Windows NT 10.0", "Macintosh"): answers a name people read, and its kind."""
    n = name.strip()
    if n == "X11" or n.startswith("X11;") or n.startswith("Linux"):
        return "Linux computer", "linux"
    if n.startswith("Windows NT") or n == "Windows":
        return "Windows PC", "windows"
    if n == "Macintosh":
        return "Mac", "mac"
    return name, None

class Accounts:
    """accounts.json: people, signed-in devices (only a fingerprint of each key) and invites."""

    def __init__(self, data: Path):
        self.data = data = data.resolve()
        self.file = data / "accounts.json"
        data.mkdir(parents=True, exist_ok=True)
        os.chmod(data, 0o700)
        self.load()

    def stamp(self):
        try:
            return self.file.stat().st_mtime_ns
        except OSError:
            return None

    def load(self):
        try:
            db = json.loads(self.file.read_text(encoding="utf-8"))
            if not isinstance(db, dict):
                raise ValueError
        except FileNotFoundError:
            db = {}
        except (OSError, ValueError) as e:
            # Never go on as if there were no accounts (4.1.1): the next save would sign everyone out for good.
            if getattr(self, "db", None):
                print(f"Couldn't read accounts.json ({type(e).__name__}); keeping what was read before.", flush=True)
                return
            raise SystemExit(f"Couldn't read {self.file} ({e}). Nothing was changed.")
        for k in ("users", "sessions", "invites", "settings"):
            db.setdefault(k, {})
        self.db = db
        self.seen = self.stamp()
        self.base = copy.deepcopy(db)

    def sync(self) -> bool:
        """Changed by one of the commands (adduser, invite, google…) since we last looked?"""
        if self.stamp() != self.seen:
            self.load()
            return True
        return False

    # With several servers, each can change this file at the same moment (4.1.1). So it also says what was
    # taken out and when ("gone"), and when a person or the settings last changed ("changed"), and the
    # servers put their files together instead of the newest one replacing the others: before, someone
    # who had just signed in at one server was signed out when another one saved its own list.

    def note_changes(self):
        gone = self.db.setdefault("gone", {})
        changed = self.db.setdefault("changed", {})
        t = now()
        for part, life in (("users", None), ("sessions", SESSION_LIFE), ("invites", 30 * 86400)):
            was, here, out = self.base.get(part) or {}, self.db[part], gone.setdefault(part, {})
            for k in was:
                if k not in here:
                    out[k] = t
            for k in [k for k, at in out.items() if life and t - at > life]:
                del out[k]
        people = changed.setdefault("users", {})
        for name, u in self.users.items():
            if u != (self.base.get("users") or {}).get(name):
                people[name] = t
        if self.settings != (self.base.get("settings") or {}):
            changed["settings"] = t

    def merge(self, other: dict, newer: bool, main: str | None = None) -> set[str] | None:
        """Puts another server's accounts together with these. `newer`: its file was saved last (decides
        where neither says when it changed). `main`: which of the two is the main server, "theirs" or
        "ours": it says what the addresses are. None: nothing was new here. Otherwise the people whose
        server has to start again."""
        if not isinstance(other, dict) or any(not isinstance(other.get(k), dict) for k in ("users", "sessions", "settings")):
            return None
        mine, old = copy.deepcopy(self.db), copy.deepcopy(self.db)
        part = lambda db, a, b: ((db.get(a) or {}).get(b) or {})
        gone = {}
        for k in ("users", "sessions", "invites"):
            a, b = part(mine, "gone", k), part(other, "gone", k)
            gone[k] = {x: max(a.get(x, 0), b.get(x, 0)) for x in {*a, *b}}
        at_mine, at_theirs = part(mine, "changed", "users"), part(other, "changed", "users")
        users, stale = {}, []
        for name in sorted({*mine["users"], *other["users"]}):
            a, b = mine["users"].get(name), other["users"].get(name)
            ta, tb = at_mine.get(name, 0), at_theirs.get(name, 0)
            theirs = a is None or (b is not None and (tb > ta or (tb == ta and newer)))
            u = b if theirs else a
            if name in gone["users"] and gone["users"][name] >= u.get("created", 0):
                continue
            users[name] = u
            if a and b and a.get("password") != b.get("password"):       # signed in with the old password since
                stale.append((name, mine if theirs else other, max(ta, tb)))
        sessions = {}
        for k in {*mine["sessions"], *other["sessions"]}:
            a, b = mine["sessions"].get(k), other["sessions"].get(k)
            s = max((x for x in (a, b) if x), key=lambda x: (x.get("seen", 0), json.dumps(x, sort_keys=True)))
            if k in gone["sessions"] or s.get("user") not in users:
                continue
            if any(s["user"] == n and k in db["sessions"] and s.get("created", 0) > t > 0 for n, db, t in stale):
                continue
            sessions[k] = s
        invites = {k: v for k, v in {**(other.get("invites") or {}), **mine["invites"]}.items() if k not in gone["invites"]}
        # Two people added at two servers at once can get the same place (its ports): the later one moves.
        taken = set()
        for name in sorted(users, key=lambda n: (users[n].get("created", 0), n)):
            if users[name]["slot"] in taken:
                users[name] = {**users[name], "slot": next(i for i in range(len(users) + 1)
                                                            if i not in taken and all(u["slot"] != i for u in users.values()))}
            taken.add(users[name]["slot"])
        ta, tb = (mine.get("changed") or {}).get("settings", 0), (other.get("changed") or {}).get("settings", 0)
        settings = dict(other["settings"] if tb > ta or (tb == ta and newer) else mine["settings"])
        if main:
            lead = other["settings"] if main == "theirs" else mine["settings"]
            for k in ("public", "servers", "id_root"):
                settings.pop(k, None)
                if k in lead:
                    settings[k] = lead[k]
        self.db = {**mine, "users": users, "sessions": sessions, "invites": invites, "settings": settings, "gone": gone,
                   "changed": {"users": {n: max(at_mine.get(n, 0), at_theirs.get(n, 0)) for n in users
                                         if n in at_mine or n in at_theirs}, **({"settings": max(ta, tb)} if ta or tb else {})}}
        blank = {"gone": {"users": {}, "sessions": {}, "invites": {}}, "changed": {"users": {}}}
        if self.db == {**blank, **old}:
            self.db = old
            return None
        self.write()
        for name in users:
            (self.music(name) / "Floaters").mkdir(parents=True, exist_ok=True)
        return {n for n in old["users"] if n not in users or old["users"][n]["slot"] != users[n]["slot"]}

    def save(self):
        self.note_changes()
        self.write()

    def write(self):
        tmp = self.file.with_suffix(".tmp")
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(json.dumps(self.db, indent=1))
        tmp.replace(self.file)
        self.seen = self.stamp()
        self.base = copy.deepcopy(self.db)

    @property
    def settings(self) -> dict:
        return self.db["settings"]

    def google(self) -> dict | None:
        g = self.settings.get("google")
        return g if g and g.get("id") and g.get("secret") and self.settings.get("public") else None

    def by_email(self, email: str) -> str | None:
        email = email.strip().lower()
        return next((n for n, u in self.users.items() if email and u.get("email") == email), None)

    def find(self, login: str) -> str | None:
        """A name, or the email linked to it."""
        login = login.strip().lower()
        if login in self.users:
            return login
        return self.by_email(login) if "@" in login else None

    def name_for(self, email: str) -> str:
        base = re.sub(r"[^a-z0-9_.-]", "", email.split("@")[0].lower()).lstrip("._-")[:20]
        if not NAME_RULE.match(base):
            base = "listener"
        name, n = base, 2
        while name in self.users:
            name, n = f"{base}{n}", n + 1
        return name

    @property
    def users(self) -> dict:
        return self.db["users"]

    def home(self, name: str) -> Path:
        return self.data / "users" / name

    def music(self, name: str) -> Path:
        return self.home(name) / "Music"

    def add_user(self, name: str, hashed: dict | None, owner: bool = False, email: str | None = None) -> dict:
        slots = {u["slot"] for u in self.users.values()}
        slot = next(i for i in range(len(slots) + 1) if i not in slots)
        user = {"slot": slot, "owner": owner, "created": now(), "password": hashed,
                "quota": None if owner else DEFAULT_QUOTA}
        if email:
            user["email"] = email.strip().lower()
        self.users[name] = user
        (self.music(name) / "Floaters").mkdir(parents=True, exist_ok=True)
        self.save()
        return user

    def new_session(self, name: str, device: str) -> str:
        token = secrets.token_urlsafe(32)
        self.db["sessions"][digest(token)] = {"user": name, "device": device[:80] or "A device",
                                               "created": now(), "seen": now()}
        self.save()
        return token

    def session(self, token: str | None) -> tuple[str, dict] | None:
        if not token:
            return None
        key = digest(token)
        s = self.db["sessions"].get(key)
        if not s or s["user"] not in self.users:
            return None
        if now() - s.get("seen", 0) > SESSION_LIFE:
            del self.db["sessions"][key]
            self.save()
            return None
        if now() - s.get("seen", 0) > 3600:       # note it about once an hour
            s["seen"] = now()
            self.save()
        return key, s

    def end_sessions(self, name: str, keep: str | None = None) -> list[str]:
        gone = [k for k, s in self.db["sessions"].items() if s["user"] == name and k != keep]
        for k in gone:
            del self.db["sessions"][k]
        self.save()
        return gone

    def make_invite(self, by: str) -> str:
        code = "-".join(secrets.token_hex(2).upper() for _ in range(3))
        self.db["invites"][code] = {"by": by, "created": now()}
        self.save()
        return code

    def invite_ok(self, code: str) -> bool:
        inv = self.db["invites"].get(code.strip().upper())
        return bool(inv) and now() - inv["created"] <= 14 * 86400

    def take_invite(self, code: str) -> bool:
        code = code.strip().upper()
        if not self.invite_ok(code):
            return False
        del self.db["invites"][code]
        self.save()
        return True


# ---------------------------------------------------------------- each person's server

class Backend:
    """One person's musiplex_server.py, kept running, on this machine only."""

    def __init__(self, accounts: Accounts, name: str):
        self.accounts = accounts
        self.name = name
        self.used_at = now()
        self.home = accounts.home(name)
        self.music = accounts.music(name)
        slot = accounts.users[name]["slot"]
        self.offset = int(os.environ.get("MUSIPLEX_BACKEND_BASE", "100")) + 2 * slot   # two servers on one machine: tests
        self.http = 7860 + self.offset
        self.ws = 7861 + self.offset
        self.proc: asyncio.subprocess.Process | None = None
        self.token: str | None = None
        self.stopping = False
        self.size: tuple[float, int] = (0.0, 0)

    def config(self) -> Path:
        return self.home / "config" / "musiplex" / "config.json"

    async def keep_running(self):
        while not self.stopping:
            (self.music / "Floaters").mkdir(parents=True, exist_ok=True)
            env = dict(os.environ, HOME=str(self.home), XDG_CONFIG_HOME=str(self.home / "config"),
                       MUSIPLEX_CONFIG=str(self.config().parent),
                       MUSIPLEX_FLOATERS=str(self.music / "Floaters"),
                       MUSIPLEX_FILEBOX=str(self.home / "File Box"), PYTHONUNBUFFERED="1")
            # Two servers (main and backup) keep their data in different folders: songs get
            # their IDs from the main server's folder names, so playlists work on both.
            root = self.accounts.settings.get("id_root")
            if root and root != str(self.accounts.data):
                sep = "\\" if "\\" in root else "/"          # the main server may be a Windows PC (4.4)
                env.update(MUSIPLEX_ID_FROM=str(self.music), MUSIPLEX_ID_AS=sep.join((root, "users", self.name, "Music")))
            log = open(self.home / "server.log", "ab")
            # Windows (3.3.9): Musiplex Server is one .exe, which runs an account's server with --backend.
            program = [sys.executable, "--backend"] if getattr(sys, "frozen", False) else [sys.executable, str(SERVER)]
            self.proc = await asyncio.create_subprocess_exec(
                *program, "--cloud", "--music", str(self.music), "--name", "Musiplex Online",
                "--port-offset", str(self.offset), env=env, stdout=log, stderr=log, stdin=asyncio.subprocess.DEVNULL)
            log.close()
            await self.proc.wait()
            if not self.stopping:
                await asyncio.sleep(3)

    def key(self) -> str | None:
        if not self.token:
            try:
                self.token = json.loads(self.config().read_text(encoding="utf-8")).get("token")
            except (OSError, ValueError):
                pass
        return self.token

    def used(self) -> int:
        at, size = self.size
        if now() - at > 600:
            size = folder_size(self.music)
            self.size = (now(), size)
        return size

    async def stop(self):
        self.stopping = True
        if self.proc and self.proc.returncode is None:
            self.proc.terminate()
            try:
                await asyncio.wait_for(self.proc.wait(), 5)
            except asyncio.TimeoutError:
                self.proc.kill()


# ---------------------------------------------------------------- the front door

class Cloud:
    def __init__(self, accounts: Accounts, port: int):
        self.accounts = accounts
        self.port = port
        self.backends: dict[str, Backend] = {}
        self.sockets: dict[str, set] = {}          # session fingerprint -> live links
        self.failures: dict[str, list[float]] = {}  # address, or "@name" -> recent wrong tries
        self.known: dict[str, set[str]] = {}        # name -> addresses that signed in to it lately
        self.waiting: dict[str, int] = {}           # address -> live links that haven't signed in yet
        self.trips: dict[str, dict] = {}            # Google sign-ins under way (10 minutes)
        self.codes: dict[str, dict] = {}            # finished ones, waiting for the device (3 minutes)
        self.jams: dict[str, str] = {}              # Listen Together code -> whose session it is
        self.jam_adds: dict[str, float] = {}        # guest address -> last song added
        self.http: ClientSession | None = None
        self.live: dict[str, int] = {}              # name -> open live links
        self.seen_at: dict[str, float] = {}         # session fingerprint -> last request (for Devices)
        self.pair = Pair(self)
        page = page_file()
        self.page = page.read_text(encoding="utf-8") if page else "<h1>Musiplex Online</h1><p>The player page is missing.</p>"
        self.page = self.page.replace("<head>", "<head><script>window.MUSIPLEX_ONLINE=1</script>", 1)
        # The player page may run only the scripts it came with (4.2): text that slips into it (a song's
        # name, say) can never become a program that reads your sign-in.
        own = " ".join(f"'sha256-{base64.b64encode(hashlib.sha256(s.encode()).digest()).decode()}'"
                       for s in re.findall(r"<script>(.*?)</script>", self.page, re.S))
        self.page_policy = (f"default-src 'self'; script-src {own} blob:; style-src 'self' 'unsafe-inline'; "
                            "img-src 'self' https: data: blob:; media-src 'self' https: data: blob:; connect-src 'self' https: wss: blob: data:; "
                            "font-src 'self' data:; form-action 'self'; frame-src 'none'; object-src 'none'; base-uri 'none'; frame-ancestors 'none'")

    def refresh(self):
        """Pick up the commands' changes; stop the server of anyone who was removed."""
        if self.accounts.sync():
            for name in [n for n in self.backends if n not in self.accounts.users]:
                asyncio.ensure_future(self.backends.pop(name).stop())

    async def tidy(self):
        while True:
            await asyncio.sleep(60)
            t = now()
            for d, life in ((self.trips, 600), (self.codes, 180)):
                for k in [k for k, v in d.items() if t - v["created"] > life]:
                    del d[k]
            for ip in [ip for ip, v in self.failures.items() if not v or t - v[-1] > 900]:
                del self.failures[ip]
            for ip in [ip for ip, v in self.jam_adds.items() if t - v > 60]:
                del self.jam_adds[ip]
            # With a second server, a person's server here stops when nobody has used it for a
            # while, so only the one in use writes their files (the other copies them).
            if self.pair.node.peer:
                for name, b in list(self.backends.items()):
                    if not self.live.get(name) and t - b.used_at > 900:
                        self.backends.pop(name, None)
                        await b.stop()

    def backend(self, name: str) -> Backend:
        b = self.backends.get(name)
        if b is None:
            b = self.backends[name] = Backend(self.accounts, name)
            asyncio.ensure_future(b.keep_running())
        b.used_at = now()
        return b

    def servers(self) -> list[str]:
        """Every address this account's data is at (main and backup), for the apps to switch between."""
        return [x for x in self.accounts.settings.get("servers", []) if isinstance(x, str)]

    # ---- helpers

    @staticmethod
    def address(request) -> str:
        # Only Caddy, on this computer, may say who's asking. The backup's own HTTPS and Tailscale (4.4)
        # have nobody in front.
        if request.secure or (request.remote or "") not in ("127.0.0.1", "::1"):
            return request.remote or ""
        fwd = request.headers.get("X-Forwarded-For", "")
        return (fwd.split(",")[-1].strip() if fwd else "") or (request.remote or "")

    @classmethod
    def origin(cls, request) -> str:
        """Whose tries these are: the address, or for IPv6 its whole network (one home has billions of them)."""
        a = cls.address(request)
        try:
            ip = ipaddress.ip_address(a.split("%")[0])
        except ValueError:
            return a
        if ip.version == 6 and not ip.ipv4_mapped:
            return str(ipaddress.ip_network((int(ip), 64), strict=False))
        return str(ip.ipv4_mapped) if ip.version == 6 else a

    def recent(self, key: str) -> list[float]:
        r = self.failures[key] = [t for t in self.failures.get(key, []) if now() - t < 900]
        return r

    async def slow_down(self, request, name: str | None = None) -> str | None:
        """Wrong tries from one address (or at one account, from anywhere): waits longer each
        time, then stops trying for 15 minutes."""
        who = self.origin(request)

        def stopped() -> str | None:
            if len(self.recent(who)) >= 20:
                return "Too many tries. Wait 15 minutes and try again."
            # Someone guessing an account's password from many places doesn't lock out its own person.
            if name and len(self.recent("@" + name)) >= 50 and who not in self.known.get(name, ()):
                return "Too many tries for this account. Wait 15 minutes and try again."
            return None

        if (no := stopped()):
            return no
        await asyncio.sleep(min(8, len(self.recent(who)) * 0.5))
        return stopped()                       # again: many at once all waited together (4.1)

    def failed(self, request, name: str | None = None) -> float:
        t, who = now(), self.origin(request)
        for key in [who] + (["@" + name] if name else []):
            tries = self.failures.setdefault(key, [])
            tries.append(t)
            if len(tries) in (20, 50) and (key == who) == (len(tries) == 20):
                print(f"Security: too many wrong tries {'at the account ' + name if key != who else 'from ' + who}: "
                      "blocked for 15 minutes.", flush=True)
        return t

    def forgive(self, request, t: float, name: str | None = None):
        """It was right after all: a password counts as a wrong try until it's been checked, so many
        sent at the same moment can't get past the limit."""
        for key in [self.origin(request)] + (["@" + name] if name else []):
            if t in self.failures.get(key, ()):
                self.failures[key].remove(t)

    @staticmethod
    def token_of(request) -> str | None:
        auth = request.headers.get("Authorization", "")
        if auth.startswith("Bearer "):
            return auth[7:].strip()
        return request.query.get("t")

    def who(self, request) -> tuple[str, dict] | None:
        s = self.accounts.session(self.token_of(request))
        if s:
            self.seen_at[s[0]] = now()
        return s

    @staticmethod
    async def body(request) -> dict:
        if (request.content_length or 0) > 64 * 1024:
            return {}
        data = b""
        while len(data) <= 64 * 1024:
            chunk = await request.content.read(1 << 16)
            if not chunk:
                break
            data += chunk
        if len(data) > 64 * 1024:
            return {}
        try:
            b = json.loads(data or b"{}")
            return b if isinstance(b, dict) else {}
        except Exception:
            return {}

    def signed_in(self, name: str, device: str) -> web.Response:
        token = self.accounts.new_session(name, device)
        self.backend(name)
        return web.json_response({"token": token, "user": name, "owner": bool(self.accounts.users[name].get("owner"))})

    # ---- accounts

    async def login(self, request):
        b = await self.body(request)
        name = self.accounts.find(str(b.get("user", ""))[:200])
        if (wait := await self.slow_down(request, name)):
            return web.json_response({"error": wait}, status=429)
        user = self.accounts.users.get(name) if name else None
        saved = (user or {}).get("password") or DUMMY
        t = self.failed(request, name)
        ok = await asyncio.get_running_loop().run_in_executor(None, password_ok, str(b.get("password", ""))[:200], saved)
        if not ok or not user or not user.get("password"):
            return web.json_response({"error": "That name or email and password don't match."}, status=401)
        self.forgive(request, t, name)
        # An older password is kept the stronger way from now on. Not with paired servers: to them it would look
        # like a new password, which signs devices out. There it happens when the password is next changed.
        if saved.get("n") != STRONG["n"] and not self.pair.node.peers:
            user["password"] = await asyncio.get_running_loop().run_in_executor(None, hash_password, str(b.get("password", ""))[:200])
            self.accounts.save()
        self.known.setdefault(name, set()).add(self.origin(request))
        return self.signed_in(name, str(b.get("device", "")))

    async def signup(self, request):
        b = await self.body(request)
        if (wait := await self.slow_down(request)):
            return web.json_response({"error": wait}, status=429)
        name = str(b.get("user", "")).strip().lower()
        password = str(b.get("password", ""))
        if not self.accounts.invite_ok(str(b.get("invite", ""))):     # first, so only invited people learn which names are taken
            self.failed(request)
            return web.json_response({"error": "That invite code didn't work. Ask for a new one (they last 14 days)."}, status=403)
        if not NAME_RULE.match(name):
            return web.json_response({"error": "Pick a name of 2–24 letters or numbers (dots, dashes and _ are fine too)."}, status=400)
        if name in self.accounts.users:
            return web.json_response({"error": "That name is taken. Try another."}, status=409)
        if (problem := password_problem(password)):
            return web.json_response({"error": problem}, status=400)
        if not self.accounts.take_invite(str(b.get("invite", ""))):
            self.failed(request)
            return web.json_response({"error": "That invite code didn't work. Ask for a new one (they last 14 days)."}, status=403)
        hashed = await asyncio.get_running_loop().run_in_executor(None, hash_password, password, None, self.pair.strong())
        self.accounts.add_user(name, hashed)
        return self.signed_in(name, str(b.get("device", "")))

    async def logout(self, request):
        s = self.who(request)
        if s:
            key, _ = s
            self.accounts.db["sessions"].pop(key, None)
            self.accounts.save()
            await self.cut(key)
        return web.json_response({})

    async def me(self, request):
        s = self.who(request)
        if not s:
            return web.json_response({"error": "signed out"}, status=401)
        key, sess = s
        name = sess["user"]
        user = self.accounts.users[name]
        b = self.backend(name)
        used = await asyncio.get_running_loop().run_in_executor(None, b.used)
        devices = [{"device": readable_device(x["device"])[0], "seen": x.get("seen"), "here": k == key}
                   for k, x in self.accounts.db["sessions"].items() if x["user"] == name]
        free = shutil.disk_usage(self.accounts.data).free
        return web.json_response({"user": name, "owner": bool(user.get("owner")), "quota": user.get("quota"),
                                  "used": used, "free": free, "devices": devices, "email": user.get("email"),
                                  "password": bool(user.get("password")), "google": bool(self.accounts.google()),
                                  "servers": self.servers()})

    async def devices(self, request):
        """Settings › Devices: which of your devices are on now (asked in the last few minutes, or
        connected), and whether each server (main and backup) is up. ?kind=mac|iphone|ipad|android|
        windows|linux|web says what the asking device is."""
        s = self.who(request)
        if not s:
            return web.json_response({"error": "signed out"}, status=401)
        key, sess = s
        kind = request.query.get("kind", "")[:20]
        if kind and sess.get("kind") != kind:
            sess["kind"] = kind
            self.accounts.save()
        name = sess["user"]
        found: dict[str, dict] = {}
        for k, x in self.accounts.db["sessions"].items():
            if x["user"] != name:
                continue
            last = max(self.seen_at.get(k, 0), x.get("seen", 0))
            on = bool(self.sockets.get(k)) or now() - self.seen_at.get(k, 0) < ONLINE_WINDOW
            label, guessed = readable_device(x.get("device") or "A device")
            d = found.get(label.lower())
            if d is None:
                found[label.lower()] = {"name": label, "kind": x.get("kind") or guessed, "online": on, "seen": last, "here": k == key}
            else:
                d["online"] = d["online"] or on
                d["seen"] = max(d["seen"], last)
                d["here"] = d["here"] or k == key
                d["kind"] = d["kind"] or x.get("kind")
        devices = sorted(found.values(), key=lambda d: (not d["here"], not d["online"], -d["seen"]))
        return web.json_response({"devices": devices, "servers": self.pair.servers_now()})

    async def options(self, request):
        """What this server offers on its sign-in screen."""
        return web.json_response({"google": bool(self.accounts.google()), "servers": self.servers()})

    async def invite(self, request):
        s = self.who(request)
        if not s:
            return web.json_response({"error": "signed out"}, status=401)
        name = s[1]["user"]
        if not self.accounts.users[name].get("owner"):
            return web.json_response({"error": "Only the owner can invite people."}, status=403)
        return web.json_response({"code": self.accounts.make_invite(name)})

    async def password(self, request):
        s = self.who(request)
        if not s:
            return web.json_response({"error": "signed out"}, status=401)
        key, sess = s
        b = await self.body(request)
        user = self.accounts.users[sess["user"]]
        loop = asyncio.get_running_loop()
        if (wait := await self.slow_down(request, sess["user"])):
            return web.json_response({"error": wait}, status=429)
        t = self.failed(request, sess["user"])
        right = not user.get("password") or await loop.run_in_executor(None, password_ok, str(b.get("old", ""))[:200], user["password"])
        if right:
            self.forgive(request, t, sess["user"])
        else:
            return web.json_response({"error": "Your current password isn't right."}, status=403)
        new = str(b.get("new", ""))
        if (problem := password_problem(new)):
            return web.json_response({"error": problem}, status=400)
        user["password"] = await loop.run_in_executor(None, hash_password, new, None, self.pair.strong())
        self.accounts.save()
        for k in self.accounts.end_sessions(sess["user"], keep=key):
            await self.cut(k)
        return web.json_response({})

    async def signout_others(self, request):
        s = self.who(request)
        if not s:
            return web.json_response({"error": "signed out"}, status=401)
        key, sess = s
        for k in self.accounts.end_sessions(sess["user"], keep=key):
            await self.cut(k)
        return web.json_response({})

    # ---- Continue with Google
    #
    # 1. The device makes a secret, keeps it, and sends begin() a fingerprint of it (PKCE).
    # 2. It opens the address begin() answers (go → Google → back) in a browser.
    # 3. back() checks the Google account with Google and sends the browser to the device with a
    #    one-time code, which only works with the secret from step 1 (exchange()), so a code
    #    caught on the way, or a link someone sends you, is no use to anyone else.

    def google_failed(self, trip: dict | None, error: str):
        return self.google_done(trip, error=error)

    def google_done(self, trip: dict | None, code: str | None = None, error: str | None = None, linked: bool = False):
        app = (trip or {}).get("app")
        q = {"code": code} if code else {"error": error} if error else {"linked": "1"}
        if app == "web":
            raise web.HTTPFound("/#" + urllib.parse.urlencode({("google-" + k if k != "code" else "google"): v for k, v in q.items()}))
        if app == "apple":
            raise web.HTTPFound("musiplex://signin?" + urllib.parse.urlencode(q))
        back = "musiplex://signin?" + urllib.parse.urlencode(q)
        text = html.escape(error or ("Signed in. Going back to Musiplex…" if code else "Done."))
        button = f'<p><a href="{html.escape(back)}" style="display:inline-block;padding:14px 22px;border-radius:12px;background:#f2b23c;color:#20140b;text-decoration:none;font-weight:600">Back to Musiplex</a></p>' if app == "android" else ""
        script = f"<script>location.href={json.dumps(back)}</script>" if app == "android" else ""
        return web.Response(content_type="text/html", headers={"Cache-Control": "no-store"}, text=(
            '<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><title>Musiplex</title>'
            '<body style="font:17px -apple-system,system-ui,sans-serif;background:#1f1611;color:#fbf3e6;text-align:center;padding:60px 24px">'
            f"<h2>Musiplex</h2><p>{text}</p>{button}{script}</body>"))

    async def google_begin(self, request):
        g = self.accounts.google()
        if not g:
            return web.json_response({"error": "Google sign-in isn't turned on for this server."}, status=404)
        b = await self.body(request)
        app = b.get("app") if b.get("app") in APPS else "web"
        cc = str(b.get("cc", ""))
        if not re.fullmatch(r"[A-Za-z0-9_-]{43}", cc):
            return web.json_response({"error": "This app needs updating for Google sign-in."}, status=400)
        link = None
        if b.get("link"):                         # add Google to the account this device is signed in to
            s = self.who(request)
            if not s:
                return web.json_response({"error": "signed out"}, status=401)
            link = s[1]["user"]
        invite = str(b.get("invite") or "").strip().upper()[:20]
        if invite:
            if (wait := await self.slow_down(request)):
                return web.json_response({"error": wait}, status=429)
            if not self.accounts.invite_ok(invite):
                self.failed(request)
                return web.json_response({"error": "That invite code didn't work. Ask for a new one (they last 14 days)."}, status=403)
        ip = self.address(request)
        if len(self.trips) > 1000 or sum(t["ip"] == ip for t in self.trips.values()) >= 10:
            return web.json_response({"error": "Busy. Try again in a few minutes."}, status=429)
        state = secrets.token_urlsafe(24)
        self.trips[state] = {"ip": ip, "app": app, "cc": cc, "device": str(b.get("device", ""))[:80], "invite": invite,
                             "link": link, "created": now(), "verifier": secrets.token_urlsafe(48),
                             "nonce": secrets.token_urlsafe(16)}
        return web.json_response({"url": f"{self.accounts.settings['public']}/account/google/go?s={state}"})

    async def google_go(self, request):
        g = self.accounts.google()
        trip = self.trips.get(request.query.get("s", ""))
        if not g or not trip or now() - trip["created"] > 600:
            return self.google_failed(None, "That sign-in link has expired. Go back to Musiplex and try again.")
        q = {"client_id": g["id"], "redirect_uri": self.pair.public() + "/account/google/back",
             "response_type": "code", "scope": "openid email", "state": request.query["s"], "prompt": "select_account",
             "nonce": trip["nonce"], "code_challenge": challenge(trip["verifier"]), "code_challenge_method": "S256"}
        raise web.HTTPFound(GOOGLE_AUTH + "?" + urllib.parse.urlencode(q))

    async def google_back(self, request):
        trip = self.trips.pop(request.query.get("state", ""), None)
        g = self.accounts.google()
        if not trip or not g or now() - trip["created"] > 600:
            return self.google_failed(None, "That sign-in took too long. Go back to Musiplex and try again.")
        if request.query.get("error") or not request.query.get("code"):
            return self.google_failed(trip, "Google sign-in was cancelled.")
        try:
            async with ClientSession(timeout=ClientTimeout(total=20)) as http:
                async with http.post(GOOGLE_TOKEN, data={
                        "code": request.query["code"], "client_id": g["id"], "client_secret": g["secret"],
                        "redirect_uri": self.pair.public() + "/account/google/back",
                        "grant_type": "authorization_code", "code_verifier": trip["verifier"]}) as r:
                    answer = await r.json(content_type=None)
                    if r.status != 200:
                        raise ValueError(answer.get("error"))
            claims = jwt_claims(answer["id_token"])
        except Exception:
            return self.google_failed(trip, "Couldn't check your Google account with Google. Try again.")
        aud = claims.get("aud")
        if (claims.get("iss") not in GOOGLE_ISSUERS or (aud != g["id"] and not (isinstance(aud, list) and g["id"] in aud))
                or float(claims.get("exp", 0)) < now() - 60 or claims.get("nonce") != trip["nonce"]):
            return self.google_failed(trip, "Google's answer didn't check out. Try again.")
        email = str(claims.get("email", "")).strip().lower()
        if not email or claims.get("email_verified") not in (True, "true"):
            return self.google_failed(trip, "That Google account has no confirmed email address.")
        self.refresh()
        users = self.accounts.users
        if trip["link"]:
            name = trip["link"]
            other = self.accounts.by_email(email)
            if name not in users:
                return self.google_failed(trip, "That account is gone.")
            if other and other != name:
                return self.google_failed(trip, f"{email} already signs in to another Musiplex account here.")
            if users[name].get("email") not in (None, email):
                # So a stolen device key can't swap in someone else's Google account for good.
                return self.google_failed(trip, f"This account already uses {users[name]['email']}. The server's owner "
                                                "can change it (musiplex-cloud email).")
            users[name]["email"] = email
            self.accounts.save()
            return self.google_done(trip, linked=True)
        name = self.accounts.by_email(email)
        if not name:
            if not trip["invite"]:
                return self.google_failed(trip, f"No account here uses {email} yet. If you were sent an invite code, "
                                                "choose \"I have an invite code\" and then Continue with Google.")
            if not self.accounts.take_invite(trip["invite"]):
                return self.google_failed(trip, "That invite code didn't work. Ask for a new one (they last 14 days).")
            name = self.accounts.name_for(email)
            self.accounts.add_user(name, None, email=email)
        code = secrets.token_urlsafe(24)
        self.codes[code] = {"user": name, "device": trip["device"], "cc": trip["cc"], "created": now()}
        return self.google_done(trip, code=code)

    async def google_exchange(self, request):
        """The device trades the one-time code, and the secret only it has, for its sign-in key."""
        b = await self.body(request)
        if (wait := await self.slow_down(request)):
            return web.json_response({"error": wait}, status=429)
        c = self.codes.pop(str(b.get("code", "")), None)
        if not c or now() - c["created"] > 180:
            self.failed(request)
            return web.json_response({"error": "That sign-in expired. Try again."}, status=400)
        if not hmac.compare_digest(challenge(str(b.get("verifier", ""))), c["cc"]):
            self.failed(request)
            return web.json_response({"error": "That sign-in was started on another device. Try again here."}, status=403)
        if c["user"] not in self.accounts.users:
            return web.json_response({"error": "That account is gone."}, status=403)
        return self.signed_in(c["user"], c["device"])

    async def cut(self, key: str):
        for ws in list(self.sockets.pop(key, ())):
            await ws.close()

    # ---- the page and plain checks

    async def page_view(self, request):
        return web.Response(text=self.page, content_type="text/html",
                            headers={"Cache-Control": "no-store", "Content-Security-Policy": self.page_policy})

    async def ping(self, request):
        return web.Response(text="musiplex")

    # ---- passed through to the person's server

    async def passthrough(self, request):
        path = request.path
        if path == "/jam" or path.startswith("/jam/"):
            return await self.jam(request)
        if not any(path == p or (p.endswith("/") and path.startswith(p)) for p in PASSED):
            return web.Response(status=404)
        s = self.who(request)
        if not s:
            return web.Response(status=401)
        name = s[1]["user"]
        b = self.backend(name)
        key = b.key()
        if not key:
            return web.Response(status=503, text="Starting up, try again in a few seconds.")
        if request.method == "POST" and path in ("/floaters/add", "/library/add"):
            size = request.content_length
            if size is None:
                return web.Response(status=411, text="Send the song's size (Content-Length).")
            quota = self.accounts.users[name].get("quota")
            used = await asyncio.get_running_loop().run_in_executor(None, b.used)
            if quota is not None and used + size > quota:
                return web.json_response({"error": f"You've used your {quota // GB} GB."}, status=507)
            if shutil.disk_usage(self.accounts.data).free - size < 2 * GB:
                return web.json_response({"error": "The server is full."}, status=507)
            b.size = (b.size[0], b.size[1] + size)
        return await self.forward(request, b, [(k, v) for k, v in request.query.items() if k != "t"] + [("t", key)])

    async def jam(self, request):
        """Listen Together guests: no account, just the code, sent to whoever started it."""
        if (wait := await self.slow_down(request)):
            return web.Response(status=429, text=wait)
        name = self.jams.get(request.query.get("c", "")) or (next(iter(self.backends), None) if request.path == "/jam" else None)
        if not name or name not in self.accounts.users:
            self.failed(request)
            return web.Response(status=403)
        if request.method == "POST":
            # Adding a song: one every few seconds per guest. Pause, skip and play: a moment apart.
            key, gap = (self.address(request), 4) if request.path == "/jam/add" else ("tap " + self.address(request), 0.7)
            if now() - self.jam_adds.get(key, 0) < gap:
                return web.Response(status=429)
            self.jam_adds[key] = now()
        return await self.forward(request, self.backend(name), list(request.query.items()))

    def note_jam(self, name: str, state):
        if isinstance(state, dict):
            for code in [c for c, n in self.jams.items() if n == name]:
                del self.jams[code]
            if state.get("jam"):
                self.jams[str(state["jam"])] = name

    async def forward(self, request, b: Backend, query: list):
        path = request.path
        headers = {h: request.headers[h] for h in ("Range", "Content-Type", "Content-Length", "Accept-Encoding", "If-None-Match",
                                                    "If-Modified-Since") if h in request.headers}
        url = f"http://127.0.0.1:{b.http}{path}"
        data = request.content if request.method == "POST" else None
        out = None
        try:
            async with self.http.request(request.method, url, params=query, headers=headers, data=data,
                                         allow_redirects=False) as r:
                if r.status == 401 and not path.startswith("/jam"):
                    b.token = None        # as above: its key changed, the person is still signed in
                    return web.Response(status=503, text="Starting up, try again in a few seconds.")
                out = web.StreamResponse(status=r.status, headers={**CORS, **{h: r.headers[h] for h in KEEP_HEADERS if h in r.headers}})
                await out.prepare(request)
                async for chunk in r.content.iter_chunked(1 << 16):
                    await out.write(chunk)
                await out.write_eof()
                return out
        except (ClientError, OSError, asyncio.TimeoutError):
            if out is not None:          # the device went away mid-song: nothing more to say
                return out
            return web.Response(status=502)

    async def socket(self, request):
        who = self.origin(request)
        if self.waiting.get(who, 0) >= WAITING:
            return web.Response(status=429)
        self.waiting[who] = self.waiting.get(who, 0) + 1
        try:
            ws = web.WebSocketResponse(heartbeat=None, max_msg_size=16 << 20)
            await ws.prepare(request)
            first = await ws.receive(timeout=15)
        except asyncio.TimeoutError:
            await ws.close()
            return ws
        finally:
            self.waiting[who] -= 1
            if not self.waiting[who]:
                del self.waiting[who]
        if first.type != WSMsgType.TEXT:
            await ws.close()
            return ws
        try:
            hello = json.loads(first.data)
        except ValueError:
            hello = {}
        s = None
        if hello.get("type") == "hello" and isinstance(hello.get("token"), str):
            s = self.accounts.session(hello["token"])
            if not s and await self.pair.ask_accounts():       # signed in at another server a moment ago (4.1.1)
                s = self.accounts.session(hello["token"])
        if not s:
            await ws.send_str(json.dumps({"type": "denied", "signIn": True}))
            await ws.close()
            return ws
        key, sess = s
        token = hello["token"]
        b = self.backend(sess["user"])
        up = None
        for _ in range(40):                       # just started: give it a moment
            if b.key():
                try:
                    up = await self.http.ws_connect(f"ws://127.0.0.1:{b.ws}/", heartbeat=None, max_msg_size=16 << 20)
                    break
                except Exception:
                    pass
            if ws.closed:
                break
            await asyncio.sleep(0.5)
        if up is None:
            # Still starting: just hang up, and the device tries again. (Before 4.1.1 this answered "denied",
            # and an iPhone took that for signed out and threw its key away.)
            await ws.close(code=1013, message=b"starting")
            return ws
        self.sockets.setdefault(key, set()).add(ws)
        self.live[sess["user"]] = self.live.get(sess["user"], 0) + 1

        def inward(text: str) -> str:
            try:
                m = json.loads(text)
            except ValueError:
                return text
            if isinstance(m, dict) and m.get("type") == "hello":
                m["token"] = b.key()
                m.pop("pin", None)
                return json.dumps(m)
            return text

        def outward(text: str) -> str | None:
            try:
                m = json.loads(text)
            except ValueError:
                return text
            if isinstance(m, dict) and m.get("type") == "denied":
                b.token = None            # its key changed: read it again. The person is still signed in.
                return None
            if isinstance(m, dict) and m.get("type") in ("welcome", "state", "promoted"):
                self.note_jam(sess["user"], m.get("state"))
            if isinstance(m, dict) and m.get("type") == "welcome":
                m["token"], m["hosts"] = token, self.servers()
                return json.dumps(m)
            return text

        async def from_device():
            await up.send_str(inward(first.data))
            async for msg in ws:
                if msg.type == WSMsgType.TEXT:
                    if self.accounts.session(token) is None:
                        break
                    await up.send_str(inward(msg.data))
                elif msg.type in (WSMsgType.CLOSE, WSMsgType.ERROR):
                    break

        async def from_server():
            async for msg in up:
                if msg.type == WSMsgType.TEXT:
                    out = outward(msg.data)
                    if out is None:
                        break
                    await ws.send_str(out)
                elif msg.type in (WSMsgType.CLOSE, WSMsgType.ERROR):
                    break

        tasks = [asyncio.ensure_future(from_device()), asyncio.ensure_future(from_server())]
        try:
            await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
        finally:
            for t in tasks:
                t.cancel()
            self.sockets.get(key, set()).discard(ws)
            self.live[sess["user"]] = max(0, self.live.get(sess["user"], 1) - 1)
            b.used_at = now()
            await up.close()
            await ws.close()
        return ws

    # ---- running

    @web.middleware
    async def open_to_apps(self, request, handler):
        self.refresh()
        if request.method == "OPTIONS":
            return web.Response()
        return await handler(request)

    @staticmethod
    async def headers(request, resp):
        """The Windows and Android apps show the player page from their own address, so the
        answers here may be read from any page (keys travel in the address, never cookies)."""
        resp.headers.update(CORS)
        resp.headers.update({k: v for k, v in SECURITY.items() if k != "Content-Security-Policy" or k not in resp.headers})
        if request.secure:
            resp.headers["Strict-Transport-Security"] = "max-age=31536000"

    async def run(self):
        self.http = ClientSession(timeout=ClientTimeout(total=None, sock_connect=5), auto_decompress=False)
        if not self.pair.node.backup:          # a backup starts each person's server only when it's used
            for name in self.accounts.users:
                self.backend(name)
        app = web.Application(middlewares=[self.open_to_apps], client_max_size=1 << 20)  # songs stream through, unlimited
        app.on_response_prepare.append(self.headers)
        r = app.router
        r.add_get("/", self.page_view)
        r.add_get("/app", self.page_view)
        r.add_get("/ping", self.ping)
        r.add_get("/ws", self.socket)
        r.add_post("/account/login", self.login)
        r.add_post("/account/signup", self.signup)
        r.add_post("/account/logout", self.logout)
        r.add_get("/account/me", self.me)
        r.add_post("/account/invite", self.invite)
        r.add_post("/account/password", self.password)
        r.add_post("/account/signout-others", self.signout_others)
        r.add_get("/account/options", self.options)
        r.add_get("/account/devices", self.devices)
        r.add_post("/account/google/begin", self.google_begin)
        r.add_get("/account/google/go", self.google_go)
        r.add_get("/account/google/back", self.google_back)
        r.add_post("/account/exchange", self.google_exchange)
        self.pair.routes(r)
        r.add_route("*", "/{tail:.*}", self.passthrough)
        runner = web.AppRunner(app, access_log=None)
        await runner.setup()
        await web.TCPSite(runner, "127.0.0.1", self.port).start()
        await self.pair.start(runner)
        asyncio.ensure_future(self.tidy())
        print(f"Musiplex Online on 127.0.0.1:{self.port} · {len(self.accounts.users)} account(s) · data in {self.accounts.data}", flush=True)
        done = asyncio.Event()
        for sig in (signal.SIGTERM, signal.SIGINT):     # stop everyone's servers with this one
            try:
                asyncio.get_running_loop().add_signal_handler(sig, done.set)
            except (NotImplementedError, AttributeError):   # Windows: it's stopped with its process tree
                pass
        try:
            await done.wait()
        finally:
            for b in self.backends.values():
                await b.stop()
            await self.http.close()
            await self.pair.close()


# ---------------------------------------------------------------- commands

def ask_password(prompt="Password: ") -> str:
    while True:
        p = getpass.getpass(prompt)
        if (problem := password_problem(p)):
            print(problem)
            continue
        if getpass.getpass("Type it again: ") != p:
            print("Those didn't match. Try again.")
            continue
        return p


def ask_email(accounts: Accounts, name: str) -> str | None:
    while True:
        email = input(f"{name}'s email, to sign in with it or with Google (Enter to skip): ").strip().lower()
        if not email:
            return None
        if not EMAIL_RULE.match(email):
            print("That doesn't look like an email address.")
        elif accounts.by_email(email):
            print(f"{email} is already used by {accounts.by_email(email)}.")
        else:
            return email


def main():
    parser = argparse.ArgumentParser(description="Musiplex Online")
    parser.add_argument("--data", default=str(DATA), help="where accounts and music are kept")
    parser.add_argument("--port", type=int, default=8780, help="port on this machine (Caddy passes HTTPS to it)")
    sub = parser.add_subparsers(dest="cmd")
    sub.add_parser("serve")
    for c in ("adduser", "passwd", "deluser"):
        sub.add_parser(c).add_argument("name")
    # The Musiplex Server app (Linux) makes the owner's account without a terminal.
    sub.choices["adduser"].add_argument("--password-stdin", action="store_true", help="read the password from the first line given")
    sub.choices["adduser"].add_argument("--email", help="their email ('' for none), instead of asking")
    sub.add_parser("invite")
    sub.add_parser("users")
    e = sub.add_parser("email")
    e.add_argument("name")
    e.add_argument("email")
    sub.add_parser("address").add_argument("url", nargs="?")
    sub.add_parser("google").add_argument("off", nargs="?", choices=["off"])
    p = sub.add_parser("pair")
    p.add_argument("--port", type=int, help="this server's HTTPS port on the home network (Android: found by itself)")
    p.add_argument("--ip", help="this server's home-network address (found by itself)")
    j = sub.add_parser("join")
    j.add_argument("code")
    j.add_argument("--port", type=int, default=8444, help="the router's outside port for this backup")
    j.add_argument("--https-port", type=int, default=8443, help="the port this backup serves HTTPS on")
    j.add_argument("--url", help="how the main server reaches this one, e.g. https://192.168.1.30:8443")
    j.add_argument("--yes", action="store_true")
    j.add_argument("--here", type=int, default=8780, help="the port this server runs on (over Tailscale)")
    j.add_argument("--domain", help="the address this backup is set up for (the setup gives it): the main server must have that one")
    sub.add_parser("servers")
    sub.add_parser("tailscale", help="reach this server over Tailscale, instead of opening ports on the router")
    sub.add_parser("unpair").add_argument("which", help="the backup's outside port, e.g. 8445 (over Tailscale: its address)")
    args = parser.parse_args()
    accounts = Accounts(Path(args.data).expanduser())

    if args.cmd in (None, "serve"):
        asyncio.run(Cloud(accounts, args.port).run())
    elif args.cmd == "pair":
        if not accounts.settings.get("public"):
            raise SystemExit("Set this server's address first: musiplex-cloud address https://YOUR-ADDRESS")
        pair_command(accounts.data, args.port, args.ip)
    elif args.cmd == "join":
        join_command(accounts.data, args.code, args.url, args.port, args.https_port, args.yes, args.domain, args.here)
    elif args.cmd == "tailscale":
        tailscale_command(accounts, args.port)
    elif args.cmd == "servers":
        servers_command(accounts.data)
    elif args.cmd == "unpair":
        unpair_command(accounts.data, args.which)
    elif args.cmd == "adduser":
        name = args.name.strip().lower()
        if not NAME_RULE.match(name):
            raise SystemExit("Pick a name of 2–24 lowercase letters or numbers (dots, dashes and _ are fine too).")
        if name in accounts.users:
            raise SystemExit(f"{name} already has an account (use passwd to change the password).")
        owner = not any(u.get("owner") for u in accounts.users.values())
        alone = not Node(accounts.data).peers
        if args.password_stdin:
            password = sys.stdin.readline().rstrip("\n")
            if (problem := password_problem(password)):
                raise SystemExit(problem)
            hashed = hash_password(password, strong=alone)
        else:
            hashed = hash_password(ask_password(), strong=alone)
        if args.email is not None:
            email = args.email.strip().lower() or None
            if email and not EMAIL_RULE.match(email):
                raise SystemExit("That doesn't look like an email address.")
        else:
            email = ask_email(accounts, name)
        accounts.add_user(name, hashed, owner=owner, email=email)
        print(f"Made {name}{' (the owner)' if owner else ''}.")
    elif args.cmd == "passwd":
        name = args.name.strip().lower()
        if name not in accounts.users:
            raise SystemExit(f"No account called {name}.")
        accounts.users[name]["password"] = hash_password(ask_password("New password: "), strong=not Node(accounts.data).peers)
        accounts.end_sessions(name)        # saves
        print(f"Changed. {name}'s devices are signed out and need the new password.")
    elif args.cmd == "deluser":
        name = args.name.strip().lower()
        if name not in accounts.users:
            raise SystemExit(f"No account called {name}.")
        if input(f"Remove {name}'s account? Their songs stay in {accounts.home(name)} until you delete that folder. [y/N] ").lower() != "y":
            return
        accounts.end_sessions(name)
        del accounts.users[name]
        accounts.save()
        print(f"Removed. Their server stops within a minute; their songs are still in {accounts.home(name)}.")
    elif args.cmd == "invite":
        owner = next((n for n, u in accounts.users.items() if u.get("owner")), None)
        if not owner:
            raise SystemExit("Make your own account first: musiplex_cloud.py adduser YOURNAME")
        print(f"Invite code (works once, for 14 days): {accounts.make_invite(owner)}")
    elif args.cmd == "users":
        for n, u in accounts.users.items():
            used = folder_size(accounts.music(n)) / GB
            quota = u.get("quota")
            print(f"{n:24} {'owner' if u.get('owner') else '':6} {used:6.1f} GB used"
                  f"{'' if quota is None else f' of {quota // GB} GB':12} {u.get('email') or ''}")
    elif args.cmd == "email":
        name = args.name.strip().lower()
        if name not in accounts.users:
            raise SystemExit(f"No account called {name}.")
        if args.email == "-":
            accounts.users[name].pop("email", None)
            accounts.save()
            print(f"{name} no longer signs in with an email or Google.")
            return
        email = args.email.strip().lower()
        if not EMAIL_RULE.match(email):
            raise SystemExit("That doesn't look like an email address.")
        if (other := accounts.by_email(email)) and other != name:
            raise SystemExit(f"{email} is already used by {other}.")
        accounts.users[name]["email"] = email
        accounts.save()
        print(f"{name} can now sign in with {email} (and Continue with Google, if it's on).")
    elif args.cmd == "address":
        if args.url:
            url = args.url.strip().rstrip("/")
            if not re.fullmatch(r"https://[a-z0-9.-]+(:\d+)?", url.lower()):
                raise SystemExit("Give the full https address, e.g. https://music.example.com")
            accounts.settings["public"] = url.lower()
            accounts.save()
        print(accounts.settings.get("public") or "Not set. e.g.: musiplex-cloud address https://music.example.com")
    elif args.cmd == "google":
        if args.off:
            accounts.settings.pop("google", None)
            accounts.save()
            print("Continue with Google is off. Everyone signs in with their password.")
            return
        public = accounts.settings.get("public")
        if not public:
            raise SystemExit("Set this server's address first: musiplex-cloud address https://YOUR-ADDRESS")
        print(f"In Google Cloud's OAuth client (Web application), the redirect address must be exactly:\n\n  {public}/account/google/back\n")
        cid = input("Client ID: ").strip()
        if not cid.endswith(".apps.googleusercontent.com"):
            raise SystemExit("That isn't a Google client ID (it ends in .apps.googleusercontent.com).")
        secret = getpass.getpass("Client secret (it won't show): ").strip()
        if len(secret) < 10:
            raise SystemExit("That client secret looks too short.")
        accounts.settings["google"] = {"id": cid, "secret": secret}
        accounts.save()
        print("Continue with Google is on. Link your own Google account: musiplex-cloud email YOURNAME you@gmail.com,\n"
              "or Settings › Account › Link Google in the app.")


if __name__ == "__main__":
    main()
