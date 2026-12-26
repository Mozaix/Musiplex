"""Two to five Musiplex Online servers that cover for each other (3.2; more than two since 4.0.1).

One main server and up to four backups (any mix of Android and Linux, usually all at home) keep the
same accounts, sign-ins, music, playlists and history. Each copies what any of the others has newer,
every few seconds, over HTTPS with the main server's certificate (so it's encrypted even at home).
The apps know every address and switch to another one by themselves when one stops answering.

- The main server is the one the router sends ports 80 and 443 to. Caddy gets its certificate.
- Each backup is reached on its own outside port of the same address (yourname.duckdns.org:8444, then
  8445, 8446 and 8447; the main server picks the next free one). It has no Caddy: this program serves
  HTTPS itself with a copy of the main server's certificate.
- Every backup joins the main server. The main server then tells the backups about each other, so they
  stay the same among themselves while the main server is off. Each two servers share their own secret.
- A server from before this only knows the main server: it still gets everything, through that one.

Pairing:  musiplex-cloud pair            (on the main server) shows a code, good for an hour
          musiplex-cloud join CODE ...   (on the backup; the setup does this for you)
          musiplex-cloud servers         the servers in this group
          musiplex-cloud unpair PORT     (on the main server) take a backup out of the group

The code holds the main server's home-network address and port and a one-time secret. After
joining, the two use a new long secret that never leaves them.
"""

from __future__ import annotations

import asyncio
import base64
import glob
import hashlib
import hmac
import ipaddress
import json
import os
import secrets
import shutil
import socket
import sys
import ssl
import time
from pathlib import Path
from urllib.parse import urlsplit

from aiohttp import ClientSession, ClientTimeout, web

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pair_code  # noqa: E402

EVERY = 15                      # seconds between looks at the other server
SETTLE_NS = 3_000_000_000       # files changed in the last 3 s aren't offered yet (still being written)
GONE_LIFE = 30 * 86400          # remember deletions this long
MAX_SERVERS = 5                 # one main server and up to four backups
FIRST_PORT = 8444               # the first backup's outside port; the next ones get the ones after it
REFUSED_WAIT = 1800             # seconds between tries at a server that says it isn't paired with this one
LOOK_AGAIN = 5                  # seconds one look at the data folder is good for (several servers ask)
TEST = os.environ.get("MUSIPLEX_PAIR_TEST") == "1"   # allows http:// between two servers on one machine


def now_ns() -> int:
    return time.time_ns()


def lan_ip() -> str | None:
    """This device's address on the home network (no packet is sent)."""
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("192.0.2.1", 9))
            ip = s.getsockname()[0]
        return ip if ipaddress.IPv4Address(ip).is_private else None
    except OSError:
        return None


def lan_url(ip: str | None, port) -> str | None:
    return f"https://{ip}:{int(port)}" if ip and port else None


def good_lan_url(url) -> bool:
    """An address the other server may tell us it has moved to: https on a home-network address."""
    import re
    m = re.fullmatch(r"(https|http)://(\d{1,3}(?:\.\d{1,3}){3}):(\d{1,5})", str(url or ""))
    if not m or (m.group(1) == "http" and not TEST) or not 0 < int(m.group(3)) < 65536:
        return False
    try:
        return ipaddress.IPv4Address(m.group(2)).is_private
    except ValueError:
        return False


def make_code(ip: str, port: int, secret: bytes) -> str:
    return pair_code.make(ip, port, secret)


def read_code(code: str) -> tuple[str, int, str]:
    """The main server's address and port, and the one-time secret (new and pre-3.3.5 codes)."""
    return pair_code.read(code, lan_ip())


def skipped(rel: str) -> bool:
    """What each server keeps to itself: its own settings, logs, and caches it rebuilds."""
    parts = rel.split("/")
    if parts[0] in ("node.json",) or rel.endswith(".tmp") or any(p.startswith(".") for p in parts):
        return True
    if parts[0] == "users" and len(parts) >= 3:
        if parts[2] == "server.log":
            return True
        if parts[2:4] == ["config", "musiplex"] and len(parts) >= 5 and parts[4] in ("library.json", "config.json", "art", "focus-block.txt"):
            return True
    return False


def same(a: Path, b: Path) -> bool:
    with open(a, "rb") as fa, open(b, "rb") as fb:
        while True:
            x, y = fa.read(1 << 16), fb.read(1 << 16)
            if x != y:
                return False
            if not x:
                return True


def port_of(address: str) -> int:
    """The outside port of a server's address."""
    return urlsplit(address).port or 443


def peer_id(secret: str) -> str:
    """A name for another server that says nothing about the secret shared with it."""
    return hashlib.sha256(b"musiplex-peer" + secret.encode()).hexdigest()[:16]


def shared_secret(a: str, b: str) -> str:
    """The secret two backups use with each other. Only the main server knows both of the secrets it's
    made from, so it can give the same one to each; it's a new one when either joins again."""
    key = "|".join(sorted((a, b))).encode()
    return base64.urlsafe_b64encode(hmac.new(key, b"musiplex-cluster", hashlib.sha256).digest()).rstrip(b"=").decode()


def safe(rel: str) -> bool:
    return bool(rel) and not rel.startswith("/") and ".." not in rel.split("/") and "\\" not in rel


class Node:
    """node.json: this server's own part (never copied): main or backup, its address, the others."""

    def __init__(self, data: Path):
        self.data = data
        self.file = data / "node.json"
        self.dir = data / ".pair"
        self.db: dict = {}
        self.seen = None
        self.load()

    def load(self):
        try:
            stamp = self.file.stat().st_mtime_ns
        except OSError:
            stamp = None
        if stamp == self.seen and self.db:
            return
        self.seen = stamp
        try:
            self.db = json.loads(self.file.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            self.db = {}
        self._upgrade()

    def _upgrade(self):
        """Before 4.0.1 there was one other server, "peer". It's still written, so an older version
        put back on this device keeps working (and what it changed there counts)."""
        one = self.db.get("peer")
        if not (one and one.get("url") and one.get("secret")):
            return
        if any(p.get("secret") == one["secret"] for p in self.db.get("peers", [])):
            return
        self.db["peers"] = [dict(one, id=peer_id(one["secret"]), role="main" if self.backup else "backup")]

    def save(self):
        first = next((p for p in self.db.get("peers", []) if p.get("secret")), None)
        if first:
            self.db["peer"] = {k: first.get(k) for k in ("url", "domain", "secret", "public")}
        else:
            self.db.pop("peer", None)
        tmp = self.file.with_suffix(".tmp")
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(json.dumps(self.db, indent=1))
        tmp.replace(self.file)
        self.seen = self.file.stat().st_mtime_ns

    @property
    def backup(self) -> bool:
        return self.db.get("role") == "backup"

    @property
    def members(self) -> list[dict]:
        """The other servers in the group, the main server first. One without a secret is an older
        version, which this one only knows about (everything goes between them through the main server)."""
        return self.db.get("peers", [])

    @property
    def peers(self) -> list[dict]:
        """The other servers this one copies from."""
        return [p for p in self.members if p.get("url") and p.get("secret")]

    def find(self, pid: str) -> dict | None:
        return next((p for p in self.members if p.get("id") == pid), None)

    @property
    def main(self) -> dict | None:
        """On a backup: the main server."""
        return next((p for p in self.peers if p.get("role") == "main"), None)

    def own_url(self) -> str | None:
        """How the other servers reach this one at home right now (it changes with the Wi‑Fi)."""
        port = self.db.get("https_port") if self.backup else self.db.get("lan_port")
        return lan_url(lan_ip(), port)

    def moved(self, pid: str, url) -> bool:
        """Another server says it's at a new home-network address (a new Wi‑Fi, or a new
        address from the router): use that from now on."""
        self.load()
        peer = self.find(pid)
        if not peer or not good_lan_url(url) or url == peer.get("url"):
            return False
        peer["url"] = url
        self.save()
        print(f"The server {peer.get('public') or ''} is now at {url}.", flush=True)
        return True

    def group(self, told) -> bool:
        """On a backup: the other backups, as the main server lists them."""
        if not isinstance(told, list):
            return False
        self.load()
        main = self.main
        if not self.backup or not main:
            return False
        now = [main]
        for t in told[:MAX_SERVERS - 2]:
            if not isinstance(t, dict) or not isinstance(t.get("id"), str):
                continue
            old = self.find(t["id"]) or {}
            p = {"id": t["id"], "role": "backup", "domain": main["domain"], "public": str(t.get("public") or "")}
            secret, url = t.get("secret"), t.get("url")
            if isinstance(secret, str) and len(secret) >= 40 and good_lan_url(url):
                # Its address: what it told this server itself, until the main server hears of a new one.
                p.update(secret=secret, listed=url, url=old["url"] if old.get("url") and old.get("listed") == url else url)
            now.append(p)
        if now == self.members:
            return False
        self.db["peers"] = now
        self.save()
        print(f"This group has {len(now) + 1} servers now.", flush=True)
        return True

    @property
    def tls(self) -> tuple[Path, Path]:
        return self.dir / "tls" / "cert.pem", self.dir / "tls" / "key.pem"


def client_ssl() -> ssl.SSLContext:
    ctx = ssl.create_default_context()
    if os.environ.get("MUSIPLEX_PAIR_CA"):        # tests: a made-up certificate authority
        ctx.load_verify_locations(os.environ["MUSIPLEX_PAIR_CA"])
    return ctx


def domain_of(public: str) -> str:
    return public.split("://", 1)[-1].split("/", 1)[0].split(":", 1)[0]


def find_cert(domain: str) -> tuple[str, str] | None:
    """The main server's certificate: a copy the Linux setup keeps up to date, or Caddy's own files."""
    places = []
    if os.environ.get("MUSIPLEX_CERT_DIR"):
        d = Path(os.environ["MUSIPLEX_CERT_DIR"])
        places.append((d / "cert.pem", d / "key.pem"))
    # Where Caddy keeps its data: $XDG_DATA_HOME/caddy, else ~/.local/share/caddy on Linux but
    # ~/caddy on Android (Termux) (3.3.7: before, an Android main server never found its certificate,
    # so its backup could never serve).
    roots = []
    if os.environ.get("XDG_DATA_HOME"):
        roots.append(Path(os.environ["XDG_DATA_HOME"]) / "caddy")
    roots += [Path.home() / ".local" / "share" / "caddy", Path.home() / "caddy"]
    for root in roots:
        for d in sorted(glob.glob(str(root / "certificates" / "*" / domain))):
            places.append((Path(d) / f"{domain}.crt", Path(d) / f"{domain}.key"))
    for cert, key in places:
        try:
            return cert.read_text(encoding="utf-8"), key.read_text(encoding="utf-8")
        except OSError:
            continue
    return None


class NotPaired(Exception):
    """The other server doesn't know this one (any more, or not yet)."""


class Pair:
    """Keeps this server and the others in its group the same."""

    def __init__(self, cloud):
        self.cloud = cloud
        self.accounts = cloud.accounts
        self.data: Path = cloud.accounts.data
        self.node = Node(self.data)
        self.index_file = self.node.dir / "index.json"
        self.index: dict = self._read_index()
        self.http: ClientSession | None = None
        self.server_ctx: ssl.SSLContext | None = None
        self.runner: web.AppRunner | None = None
        self.https_open = False
        self.cert_seen = ""
        self.last_error = ""            # this server's own trouble (its port, its free space)
        self.states: dict[str, dict] = {}
        self.files: dict[str, list[int]] = {}        # the last look at the data folder
        self.looked = 0.0
        self.look_lock = asyncio.Lock()
        self.changed: dict[str, float] = {}          # what pull changed, for a look that's under way

    def state(self, pid: str) -> dict:
        """How it's going with one other server. ok: last copied from it; seen: last heard from it;
        public: its home address didn't answer last time, so try the public one; refused: how many
        times in a row it said it doesn't know this server; tried: when it was last asked."""
        return self.states.setdefault(pid, {"ok": 0.0, "seen": 0.0, "error": "", "public": False, "refused": 0, "tried": 0.0})

    def heard(self, pid: str) -> float:
        st = self.state(pid)
        return max(st["ok"], st["seen"])

    @property
    def last_ok(self) -> float:
        return max((self.state(p["id"])["ok"] for p in self.node.peers), default=0.0)

    @property
    def problem(self) -> str:
        return self.last_error or next((e for p in self.node.peers if (e := self.state(p["id"])["error"])), "")

    # ---- what's here

    def _read_index(self) -> dict:
        try:
            ix = json.loads(self.index_file.read_text(encoding="utf-8"))
            if isinstance(ix, dict) and "files" in ix and "gone" in ix:
                return ix
        except (OSError, ValueError):
            pass
        return {"files": {}, "gone": {}}

    def _save_index(self):
        self.node.dir.mkdir(parents=True, exist_ok=True)
        tmp = self.index_file.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.index))
        tmp.replace(self.index_file)

    def scan(self) -> dict[str, list[int]]:
        files: dict[str, list[int]] = {}
        root = str(self.data)
        for folder, dirs, names in os.walk(root):
            dirs[:] = [d for d in dirs if not d.startswith(".")]
            for n in names:
                full = os.path.join(folder, n)
                rel = os.path.relpath(full, root).replace(os.sep, "/")
                if skipped(rel):
                    continue
                try:
                    st = os.stat(full)
                except OSError:
                    continue
                files[rel] = [st.st_mtime_ns, st.st_size]
        return files

    async def local(self) -> tuple[dict, dict]:
        """Files here now, and what was deleted here (noticed by comparing with the last look). With
        several servers asking, one look does for all of them for a few seconds."""
        async with self.look_lock:
            start = time.monotonic()
            if self.looked and start - self.looked < LOOK_AGAIN:
                return self.files, self.index["gone"]
            files = await asyncio.get_running_loop().run_in_executor(None, self.scan)
            # What was copied or removed during the look: as it is now.
            for rel, at in list(self.changed.items()):
                if at < start:
                    del self.changed[rel]
                elif (now := self.stat(rel)):
                    files[rel] = now
                else:
                    files.pop(rel, None)
            gone = dict(self.index["gone"])
            t = now_ns()
            for rel in self.index["files"]:
                if rel not in files and rel not in gone:
                    gone[rel] = t
            for rel in files:
                gone.pop(rel, None)
            for rel in [r for r, v in gone.items() if t - v > GONE_LIFE * 1_000_000_000]:
                del gone[rel]
            index = {"files": {r: v[0] for r, v in files.items()}, "gone": gone}
            if index != self.index:
                self.index = index
                self._save_index()
            self.files, self.looked = files, time.monotonic()
            return files, gone

    def stat(self, rel: str) -> list[int] | None:
        try:
            st = (self.data / rel).stat()
            return [st.st_mtime_ns, st.st_size]
        except OSError:
            return None

    def note(self, rel: str, gone_at: int | None = None):
        """Pull changed this file: what the next look and the next answer go by."""
        self.changed[rel] = time.monotonic()
        now = self.stat(rel)
        if now:
            self.files[rel] = now
            self.index["files"][rel] = now[0]
            self.index["gone"].pop(rel, None)
        else:
            self.files.pop(rel, None)
            self.index["files"].pop(rel, None)
            if gone_at:
                self.index["gone"][rel] = max(gone_at, self.index["gone"].get(rel, 0))

    # ---- answering the other servers

    def allowed(self, request, secret: str | None) -> bool:
        given = request.headers.get("X-Musiplex-Pair", "")
        return bool(secret) and bool(given) and hmac.compare_digest(given.encode(), secret.encode())

    def asker(self, request) -> dict | None:
        """Which of the other servers is asking (each has its own secret)."""
        return next((p for p in self.node.peers if self.allowed(request, p["secret"])), None)

    async def guard(self, request) -> web.Response | None:
        self.node.load()
        peer = self.asker(request)
        if peer:
            if not self.node.backup and request.headers.get("X-Musiplex-Cluster") and not peer.get("cluster"):
                peer["cluster"] = True                 # new enough to copy from the other backups too
                self.node.save()
            self.node.moved(peer["id"], request.headers.get("X-Musiplex-Pair-Url"))
            self.state(peer["id"]).update(seen=time.time(), refused=0)
            return None
        if (wait := await self.cloud.slow_down(request)):
            return web.json_response({"error": wait}, status=429)
        self.cloud.failed(request)
        return web.json_response({"error": "not paired"}, status=403)

    async def hello(self, request):
        """A backup joining: checks the one-time code's secret, then both switch to a long one."""
        self.node.load()
        body = await self.cloud.body(request)
        pairing = self.node.db.get("pairing") or {}
        url = str(body.get("url", ""))
        code_ok = (pairing.get("secret") and time.time() < pairing.get("until", 0)
                   and hmac.compare_digest(str(body.get("code", "")).encode(), pairing["secret"].encode())
                   and pairing.get("usedBy") in (None, url.rstrip("/")))
        if not code_ok:
            if (wait := await self.cloud.slow_down(request)):
                return web.json_response({"error": wait}, status=429)
            self.cloud.failed(request)
            return web.json_response({"error": "That pairing code isn't this server's current one: it's from an "
                                               "older pairing, or more than an hour old. Make a new one on this server "
                                               "(musiplex-cloud pair, or Add a Backup in Musiplex Server)."}, status=403)
        secret = str(body.get("secret", ""))
        try:
            port = int(body.get("port", 0))
        except (TypeError, ValueError):
            port = 0
        if not (url.startswith("https://") or TEST) or not 0 < port < 65536 or len(secret) < 40:
            return web.json_response({"error": "The backup sent an incomplete request. Update Musiplex on it and try again."}, status=400)
        mine = self.public()
        if not mine:
            return web.json_response({"error": "Set this server's address first: musiplex-cloud address https://YOUR-ADDRESS"}, status=400)
        url = url.rstrip("/")
        others = [p for p in self.node.peers if p["url"] != url]      # the same device joining again takes its own place
        if len(others) >= MAX_SERVERS - 1:
            return web.json_response({"error": f"This group already has {MAX_SERVERS} servers, the most there can be. Take one out "
                                               "first, on your main server: musiplex-cloud servers shows them, and "
                                               "musiplex-cloud unpair PORT takes one out."}, status=409)
        taken = {port_of(p["public"]) for p in others} | {port_of(mine)}
        free = next(p for p in range(FIRST_PORT, FIRST_PORT + 2 * MAX_SERVERS) if p not in taken)
        if body.get("anyPort"):                      # the backup leaves the choice to this server
            before = next((p for p in self.node.peers if p["url"] == url), None)
            port = port_of(before["public"]) if before else free
        if port in taken:
            return web.json_response({"error": f"Outside port {port} is already used by another of your servers. Use {free} for this "
                                               f"one. (If it replaces that server, first run on your main server: "
                                               f"musiplex-cloud unpair {port})"}, status=409)
        public = f"https://{domain_of(mine)}" + ("" if port == 443 else f":{port}")
        if TEST and body.get("public"):
            public = str(body["public"]).rstrip("/")
        pairing["usedBy"] = url                      # the same backup can try again within the hour
        peer = {"id": peer_id(secret), "role": "backup", "url": url, "domain": domain_of(mine), "secret": secret, "public": public}
        peers = self.node.members
        at = next((i for i, p in enumerate(peers) if p["url"] == url), len(peers))
        self.node.db.update(role="main", public=mine, pairing=pairing, peers=peers[:at] + [peer] + peers[at + 1:])
        self.node.save()
        self.accounts.sync()
        self.accounts.settings.setdefault("id_root", str(self.data))
        self.list_servers(save=True)
        return web.json_response({"domain": domain_of(mine), "public": mine, "yours": public})

    def list_servers(self, save: bool = False):
        """On the main server: the addresses the apps are told (main server first, then the backups in
        the order they joined). Checked every few seconds, as a backup's older copy of the accounts
        can arrive after a server joined or left."""
        if self.node.backup or not (self.node.members or "servers" in self.accounts.settings):
            return
        mine = self.public()
        if not mine:
            return
        self.accounts.sync()
        now = [mine] + [p["public"] for p in self.node.members]
        if save or self.accounts.settings.get("servers") != now:
            self.accounts.settings["servers"] = now
            self.accounts.save()

    def others_for(self, asker: dict) -> list[dict]:
        """On the main server, for a backup: the other backups, how to reach them, and the secret the
        two share (only when both are new enough to use it)."""
        out = []
        for p in self.node.peers:
            if p["id"] == asker["id"]:
                continue
            heard = self.heard(p["id"])
            other = {"id": p["id"], "public": p["public"], "heard": time.time() - heard if heard else None}
            if p.get("cluster") and asker.get("cluster"):
                other.update(url=p["url"], secret=shared_secret(p["secret"], asker["secret"]))
            out.append(other)
        return out

    async def manifest(self, request):
        if (no := await self.guard(request)):
            return no
        files, gone = await self.local()
        ready = now_ns() - SETTLE_NS
        answer = {"files": {r: v for r, v in files.items() if v[0] < ready}, "gone": gone,
                  "free": shutil.disk_usage(self.data).free, "url": self.node.own_url()}
        asker = self.asker(request)
        if asker and not self.node.backup:
            answer["cluster"] = self.others_for(asker)
        return web.json_response(answer)

    async def file(self, request):
        if (no := await self.guard(request)):
            return no
        rel = request.query.get("p", "")
        if not safe(rel) or skipped(rel):
            return web.json_response({"error": "no"}, status=404)
        path = self.data / rel
        if not path.is_file():
            return web.json_response({"error": "gone"}, status=404)
        return web.FileResponse(path, headers={"Cache-Control": "no-store"})

    async def cert(self, request):
        if (no := await self.guard(request)):
            return no
        if self.node.backup:
            return web.json_response({"error": "the backup has no certificate of its own"}, status=404)
        found = find_cert(domain_of(self.public() or ""))
        if not found:
            return web.json_response({"error": "no certificate yet"}, status=404)
        return web.json_response({"cert": found[0], "key": found[1]})

    async def status(self, request):
        """For the owner's Settings: are the other servers there?"""
        s = self.cloud.who(request)
        if not s:
            return web.json_response({"error": "signed out"}, status=401)
        self.node.load()
        peers = self.node.peers
        return web.json_response({"paired": bool(peers), "role": "backup" if self.node.backup else "main",
                                  "other": peers[0].get("public") if peers else None, "servers": self.servers_now(),
                                  "lastSync": self.last_ok or None, "problem": self.problem or None})

    def servers_now(self) -> list[dict]:
        """Every server in the group, the main one first, each with whether it's up: this one is (it's
        answering); another one is if it was heard from in the last minute (they ask every 15 s)."""
        self.node.load()
        out = [{"address": self.public() or "", "role": "backup" if self.node.backup else "main", "online": True, "here": True}]
        for p in self.node.members:
            heard = self.heard(p["id"])
            out.append({"address": p.get("public") or "", "role": p.get("role") or "backup",
                        "online": time.time() - heard < 60, "here": False, "seen": heard or None})
        order = {a: i for i, a in enumerate(self.accounts.settings.get("servers", []))}
        return sorted(out, key=lambda x: (x["role"] != "main", order.get(x["address"], len(order))))

    def routes(self, r):
        r.add_post("/pair/hello", self.hello)
        r.add_get("/pair/manifest", self.manifest)
        r.add_get("/pair/file", self.file)
        r.add_get("/pair/cert", self.cert)
        r.add_get("/account/pair", self.status)

    # ---- asking the other servers

    def public(self) -> str | None:
        self.node.load()
        return self.node.db.get("public") or self.accounts.settings.get("public")

    async def ask(self, peer: dict, path: str, **kw):
        assert self.http
        # At home first; when that doesn't answer (it moved to another Wi‑Fi or address), its
        # address on the internet, through the router. Whichever works tells us its new home address.
        base = peer.get("public") if self.state(peer["id"])["public"] and peer.get("public") else peer["url"]
        url = base.rstrip("/") + path
        extra = {} if url.startswith("http://") else {"ssl": client_ssl(), "server_hostname": peer["domain"]}
        headers = {"X-Musiplex-Pair": peer["secret"], "X-Musiplex-Cluster": "1"}
        if not url.startswith("http://"):
            headers["Host"] = peer["domain"]           # the main server's Caddy answers only its address
        if (mine := self.node.own_url()):
            headers["X-Musiplex-Pair-Url"] = mine
        return self.http.get(url, headers=headers, **extra, **kw)

    async def fetch(self, peer: dict, rel: str, mtime: int, size: int) -> bool | None:
        """True: copied. None: it was the same as ours (only the time differed). False: didn't work."""
        target = self.data / rel
        if shutil.disk_usage(self.data).free < size + (2 << 30):      # always keep 2 GB free
            self.last_error = "Not enough space here to copy everything from the other servers."
            return False
        incoming = self.node.dir / "incoming"
        incoming.mkdir(parents=True, exist_ok=True)
        tmp = incoming / secrets.token_hex(8)
        try:
            async with await self.ask(peer, "/pair/file", params={"p": rel}) as r:
                if r.status != 200:
                    return False
                with open(tmp, "wb") as f:
                    async for chunk in r.content.iter_chunked(1 << 16):
                        f.write(chunk)
            if (now := self.stat(rel)) and now[0] >= mtime:      # changed here while it was copied
                return False
            target.parent.mkdir(parents=True, exist_ok=True)
            if target.is_file() and target.stat().st_size == tmp.stat().st_size and same(target, tmp):
                os.utime(target, ns=(mtime, mtime))
                return None
            if rel == "accounts.json":
                os.chmod(tmp, 0o600)
            os.replace(tmp, target)
            os.utime(target, ns=(mtime, mtime))
            return True
        finally:
            tmp.unlink(missing_ok=True)

    async def pull(self, peer: dict) -> set[str]:
        """Copies what one other server has newer and removes what it deleted. Returns the
        accounts whose files changed (their servers restart, to read them)."""
        async with await self.ask(peer, "/pair/manifest", timeout=ClientTimeout(total=60)) as r:
            if r.status == 403:
                raise NotPaired
            if r.status != 200:
                raise RuntimeError(f"it said {r.status}")
            theirs = await r.json()
        self.state(peer["id"])["seen"] = time.time()
        self.node.moved(peer["id"], theirs.get("url"))
        if peer.get("role") == "main" and "cluster" in theirs:
            self.node.group(theirs["cluster"])
            for t in theirs["cluster"]:
                if isinstance(t.get("heard"), (int, float)):      # one this server can't ask itself
                    st = self.state(t["id"])
                    st["seen"] = max(st["seen"], time.time() - t["heard"])
        await self.local()
        touched: set[str] = set()
        changed = False
        try:
            for rel, (mtime, size) in theirs.get("files", {}).items():
                if not safe(rel) or skipped(rel):
                    continue
                if self.index["gone"].get(rel, 0) >= mtime:    # deleted here after they last changed it
                    continue
                mine = self.files.get(rel)
                if mine and mine[0] >= mtime:
                    continue
                got = await self.fetch(peer, rel, mtime, size)
                if got is not False:
                    changed = True
                    self.note(rel)
                    if got:
                        touched.add(rel)
            for rel, when in theirs.get("gone", {}).items():
                if not safe(rel) or skipped(rel):
                    continue
                mine = self.stat(rel)
                if mine and mine[0] < when:
                    (self.data / rel).unlink(missing_ok=True)
                    self.note(rel, when)
                    touched.add(rel)
                    changed = True
                elif not mine and self.index["gone"].get(rel, 0) < when:
                    # Never here: remembered too, so a third server that still has it doesn't bring it back.
                    self.note(rel, when)
                    changed = True
        finally:                                           # also when it goes off partway
            if changed:
                self._save_index()
            shown = sorted(touched)
            if shown:
                print(f"From {peer.get('public') or 'the other server'}: {len(shown)} change(s): "
                      f"{', '.join(shown[:5])}{' …' if len(shown) > 5 else ''}", flush=True)
        return {rel.split("/")[1] for rel in touched if rel.startswith("users/") and rel.count("/") >= 2}

    async def get_cert(self) -> bool:
        """The backup keeps a copy of the main server's certificate, and uses a renewed one at once."""
        main = self.node.main
        if not main:
            return False
        try:
            async with await self.ask(main, "/pair/cert", timeout=ClientTimeout(total=20)) as r:
                if r.status != 200:
                    return False
                got = await r.json()
        except Exception:
            return False
        cert, key = got.get("cert", ""), got.get("key", "")
        if "BEGIN CERTIFICATE" not in cert or "PRIVATE KEY" not in key or cert == self.cert_seen:
            return bool(self.cert_seen)
        cert_file, key_file = self.node.tls
        cert_file.parent.mkdir(parents=True, exist_ok=True)
        for path, text in ((cert_file, cert), (key_file, key)):
            tmp = path.with_suffix(".tmp")
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(text)
            tmp.replace(path)
        if self.server_ctx:
            self.server_ctx.load_cert_chain(cert_file, key_file)      # new connections use it straight away
        self.cert_seen = cert
        return True

    def write_status(self):
        """For the Musiplex Server app on Linux (it can't read the data folder): main or backup, and
        whether the other servers answer. Nothing secret."""
        folder = os.environ.get("MUSIPLEX_STATUS_DIR")
        if not folder:
            return
        peers = self.node.peers
        status = {"role": "backup" if self.node.backup else "main", "paired": bool(peers),
                  "other": peers[0].get("public") if peers else None, "otherHome": peers[0].get("url") if peers else None,
                  "others": [{"address": p.get("public"), "role": p.get("role"), "online": time.time() - self.heard(p["id"]) < 60,
                              "seen": self.heard(p["id"]) or None, "lastSync": self.state(p["id"])["ok"] or None}
                             for p in self.node.members],
                  "lastSync": self.last_ok or None, "problem": self.problem or None, "trouble": self.last_error or None,
                  "at": time.time()}
        if self.node.backup and peers and self.node.db.get("https_port") and not self.https_open:
            status["serving"] = False
            status["problem"] = ("Not taking over yet: it needs a copy of the main server's certificate, which it "
                                 "gets as soon as the main server is reachable. " + self.problem).strip()
        try:
            tmp = Path(folder) / "pair.json.tmp"
            tmp.write_text(json.dumps(status))
            os.chmod(tmp, 0o644)
            tmp.replace(Path(folder) / "pair.json")
        except OSError:
            pass

    async def sync(self, peer: dict):
        """Copies from one other server, if it answers."""
        st = self.state(peer["id"])
        # Taken out of the group: ask only now and then, so its wrong tries don't add up over there.
        if st["refused"] >= 3 and time.time() - st["tried"] < REFUSED_WAIT:
            return
        st["tried"] = time.time()
        try:
            for name in await self.pull(peer):
                b = self.cloud.backends.get(name)
                if b:                                  # reads the new files when it's next needed
                    self.cloud.backends.pop(name, None)
                    await b.stop()
            st.update(ok=time.time(), error="", public=False, refused=0)
        except NotPaired:
            st["refused"] += 1
            st["error"] = f"{peer.get('public') or 'The other server'} doesn't have this server in its group."
        except Exception as e:                         # it's off or away: try again soon, the other way
            st.update(error=f"Can't reach {peer.get('public') or 'the other server'} ({type(e).__name__}).",
                      public=not st["public"])

    async def loop(self):
        last_cert = 0.0
        while True:
            try:
                self.node.load()
                if self.https_open or not self.node.backup:
                    self.last_error = ""
                if self.node.main and time.time() - last_cert > 3600 and await self.get_cert():
                    last_cert = time.time()
                for pid in [p["id"] for p in self.node.peers]:      # the main server first
                    self.node.load()
                    peer = self.node.find(pid)                      # still in the group?
                    if peer and peer.get("secret"):
                        await self.sync(peer)
                self.node.load()
                self.list_servers()
                known = {p["id"] for p in self.node.members}
                self.states = {k: v for k, v in self.states.items() if k in known}
            except Exception as e:                                  # a full disk, for example: keep going
                self.last_error = f"Couldn't keep the servers the same ({type(e).__name__})."
            self.write_status()
            await asyncio.sleep(EVERY)

    # ---- the backup's own HTTPS

    def https_context(self) -> ssl.SSLContext | None:
        cert_file, key_file = self.node.tls
        if not cert_file.exists():
            return None
        ctx = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        ctx.load_cert_chain(cert_file, key_file)
        self.server_ctx = ctx
        self.cert_seen = cert_file.read_text(encoding="utf-8")
        return ctx

    async def start(self, runner: web.AppRunner):
        self.http = ClientSession(timeout=ClientTimeout(total=None, sock_connect=8, sock_read=120))
        self.runner = runner
        if self.node.backup and self.node.db.get("https_port"):
            if not await self.open_https():
                # No copy of the main server's certificate yet (just joined, or it was away): keep
                # asking in the background (3.3.6). Before, it gave up after 10 minutes until restarted.
                print("Backup server: waiting for the main server's certificate before opening HTTPS", flush=True)
                asyncio.ensure_future(self.wait_for_cert())
        asyncio.ensure_future(self.loop())

    async def open_https(self) -> bool:
        """The backup's own HTTPS port, once it has the main server's certificate. Safe to call again."""
        if self.https_open:
            return True
        port = self.node.db.get("https_port")
        if not (self.node.backup and port and self.runner) or not self.https_context():
            return False
        try:
            await web.TCPSite(self.runner, "0.0.0.0", int(port), ssl_context=self.server_ctx).start()
        except OSError as e:                           # the port is busy: try again later
            self.last_error = f"Can't open port {port} ({e.strerror or e})."
            return False
        self.https_open = True
        print(f"Backup server: HTTPS on port {port}", flush=True)
        return True

    async def wait_for_cert(self):
        delay = 5
        while not self.https_open:
            await self.get_cert()
            if await self.open_https():
                return
            await asyncio.sleep(delay)
            delay = min(delay * 2, 60)                  # every minute while the main server is away

    async def close(self):
        if self.http:
            await self.http.close()


# ---------------------------------------------------------------- commands

def pair_command(data: Path, port: int | None, ip: str | None):
    node = Node(data)
    if node.backup:
        raise SystemExit("This is a backup server. Run pair on your main server: every backup joins that one.")
    if len(node.peers) >= MAX_SERVERS - 1:
        raise SystemExit(f"This group already has {MAX_SERVERS} servers, the most there can be. "
                         "Take one out first: musiplex-cloud servers, then musiplex-cloud unpair PORT")
    ip = ip or lan_ip()
    if not ip:
        raise SystemExit("Couldn't find this device's home-network address. Give it: musiplex-cloud pair --ip 192.168.1.23")
    if port is None and os.environ.get("MUSIPLEX_HTTPS_PORT", "").isdigit():      # Linux setup
        port = int(os.environ["MUSIPLEX_HTTPS_PORT"])
    if port is None:
        conf = Path.home() / ".config" / "musiplex-online" / "ports"
        try:
            port = int(conf.read_text(encoding="utf-8").split()[1])          # Android: "HTTP HTTPS"
        except (OSError, ValueError, IndexError):
            port = 443
    secret = secrets.token_bytes(6)
    node.db["pairing"] = {"secret": secret.hex(), "until": time.time() + 3600}
    node.db["lan_port"] = port
    node.save()
    print("Pairing code for your backup server (works for an hour):\n")
    print("   " + make_code(ip, port, secret) + "\n")
    print(pair_code.NOTE)
    print(f"It points to this server at {ip}, port {port}. On the backup, run its setup and choose")
    print("\"a backup for my first server\", then type this code.")


def servers_command(data: Path, public: str | None):
    node = Node(data)
    role = "backup" if node.backup else "main"
    rows = [(role, node.db.get("public") or public or "(no address yet)", "this server")]
    rows += [(p.get("role") or "backup", p.get("public") or "", p.get("url") or "through the main server") for p in node.members]
    for role, address, home in sorted(rows, key=lambda x: x[0] != "main"):
        print(f"{role:7} {address:44} {home}")
    if not node.backup:
        left = MAX_SERVERS - len(rows)
        print(f"\nRoom for {left} more: musiplex-cloud pair" if left else "\nThat's the most there can be.")


def unpair_command(data: Path, which: str):
    node = Node(data)
    if node.backup:
        raise SystemExit("This is a backup server. Run unpair on your main server.")
    which = which.strip().rstrip("/")
    peer = next((p for p in node.members if which in (str(port_of(p["public"])), p["public"],
                                                      urlsplit(p["public"]).netloc, p["url"])), None)
    if not peer:
        raise SystemExit(f"No backup here is on {which}. musiplex-cloud servers shows them.")
    node.db["peers"] = [p for p in node.members if p is not peer]
    node.save()
    print(f"Took {peer['public']} (at home: {peer['url']}) out of the group. It keeps the copy it has, and gets nothing "
          "new.\nTurn Musiplex Online off on it, and remove its port from your router.")


async def certificate_name(ip: str, port: int, domain: str | None = None) -> str:
    """The name on the main server's certificate (a real one, from a public authority). Caddy only
    answers a connection that names the address, so give it when it's known (the setup knows it)."""
    loose = client_ssl()
    loose.check_hostname = False                 # checked below, against what the setup was told
    reader, writer = await asyncio.wait_for(
        asyncio.open_connection(ip, port, ssl=loose, server_hostname=domain or None), 15)
    try:
        cert = writer.get_extra_info("peercert") or {}
    finally:
        writer.close()
    names = [v for k, v in cert.get("subjectAltName", ()) if k == "DNS" and "*" not in v]
    if not names:
        raise SystemExit("The main server's certificate has no name. Is its address set up (Caddy running)?")
    return names[0]


async def join_async(data: Path, code: str, url: str, port: int | None, https_port: int, confirm,
                     domain: str | None = None) -> str:
    ip, main_port, once = read_code(code)
    secret = secrets.token_urlsafe(48)
    node = Node(data)
    main_url = f"https://{ip}:{main_port}"
    if TEST and os.environ.get("MUSIPLEX_PAIR_MAIN"):
        main_url = os.environ["MUSIPLEX_PAIR_MAIN"]
    extra: dict = {}
    if main_url.startswith("https://"):
        try:
            domain = await certificate_name(ip, main_port, domain)
        except ssl.SSLError as e:
            raise SystemExit(f"The main server at {ip} answered, but not with the certificate for "
                             f"{domain or 'your address'} ({e.reason or e}). Is this the same address it uses "
                             "(the DuckDNS name), and has it got its certificate (its router forwards 80 and 443)?")
        if not confirm(domain):
            raise SystemExit("Stopped. Nothing was changed.")
        # From here on, only that name, and asked for by name: Caddy sends a request on to Musiplex
        # only when it names the address (not the device's number).
        extra = {"ssl": client_ssl(), "server_hostname": domain, "headers": {"Host": domain}}
    body = {"code": once, "secret": secret, "url": url, "port": port or FIRST_PORT, "anyPort": port is None}
    if TEST and os.environ.get("MUSIPLEX_PAIR_PUBLIC"):
        body["public"] = os.environ["MUSIPLEX_PAIR_PUBLIC"]
    async with ClientSession(timeout=ClientTimeout(total=30)) as http:
        async with http.post(main_url + "/pair/hello", json=body, **extra) as r:
            try:
                got = await r.json(content_type=None)
            except ValueError:
                got = None
            if not isinstance(got, dict):
                raise SystemExit("The main server answered, but not as Musiplex. Is Musiplex Online running on it, "
                                 "and is the code from that server?")
            if r.status != 200:
                raise SystemExit(got.get("error") or f"The main server said {r.status}.")
    domain, public = got["domain"], got["yours"]
    # The other backups come with the first copy from the main server.
    node.db.update(role="backup", public=public, https_port=https_port,
                   peers=[{"id": peer_id(secret), "role": "main", "url": main_url, "domain": domain,
                           "secret": secret, "public": got["public"]}])
    node.save()
    return public


def join_command(data: Path, code: str, url: str | None, port: int | None, https_port: int, yes: bool = False,
                 expect: str | None = None):
    expect = (expect or "").strip().lower() or None

    def confirm(domain: str) -> bool:
        print(f"The main server is {domain}.")
        if expect:                    # the setup knows the address: it must be that one
            if domain.lower() != expect:
                raise SystemExit(f"That code is from a server for {domain}, but this one is set up for {expect}. "
                                 "Use the same DuckDNS name on both.")
            return True
        return yes or input("Is that your address? [Y/n] ").strip().lower() in ("", "y", "yes")

    accounts = data / "accounts.json"
    try:
        has_people = bool(json.loads(accounts.read_text(encoding="utf-8")).get("users"))
    except (OSError, ValueError):
        has_people = False
    if has_people and not Node(data).backup:
        raise SystemExit("This server already has its own accounts. A backup starts empty and copies everything "
                         "from the main server; move this server's data folder away first if you're sure.")
    ip = lan_ip()
    url = url or (f"https://{ip}:{https_port}" if ip else None)
    if not url:
        raise SystemExit("Couldn't find this device's home-network address. Give it: --url https://192.168.1.30:8443")
    try:
        public = asyncio.run(join_async(data, code, url, port, https_port, confirm, expect))
    except ValueError as e:
        raise SystemExit(str(e))
    except (OSError, asyncio.TimeoutError) as e:
        raise SystemExit(f"Couldn't reach the main server ({e}). Is it on, on the same home network (a "
                         "Wi‑Fi repeater with its own network can keep them apart), and is the code right?")
    print(f"Joined. This backup will be at {public} once your router sends outside port "
          f"{port_of(public)} to this device's port {https_port}.")
