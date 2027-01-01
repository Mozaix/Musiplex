"""Musiplex Online servers that cover for each other (two since 3.2, as many as you like since 4.1).

A main server and its backups (any mix of Android, Linux, Windows and Mac, usually all at home) keep the same
accounts, sign-ins, music, playlists and history. Each copies what the others have newer, every
few seconds, over HTTPS with the main server's certificate (so it's encrypted even at home).
The apps know every address and switch to another one by themselves when one stops answering.

- The main server is the one the router sends ports 80 and 443 to. Caddy gets its certificate.
- Each backup is reached on its own port of the same address (yourname.duckdns.org:8444, then
  8445, 8446 …). It has no Caddy: this program serves HTTPS itself with a copy of the main
  server's certificate.
- The main server introduces its backups to each other (each two get a secret of their own), so
  they keep copying from one another while the main server is off.

Over Tailscale instead (4.4): no router ports, no DuckDNS, no Caddy. Each server answers on its own
Tailscale address (http://100.x.y.z:8780; Tailscale encrypts it), only there, and only your own devices
with Tailscale on can reach it. The servers needn't be in the same home.

          musiplex-cloud tailscale       (on the main server) use Tailscale from now on
Pairing:  musiplex-cloud pair            (on the main server) shows a code, good for an hour
          musiplex-cloud join CODE ...   (on the backup; the setup does this for you)
          musiplex-cloud servers         every server of this account, and whether it's on
          musiplex-cloud unpair PORT     (on the main server) takes a backup out, by its outside port

The code holds the main server's home-network address and port and a one-time secret. After
joining, the two use a new long secret that never leaves them.
"""

from __future__ import annotations

import asyncio
import base64
import glob
import hmac
import ipaddress
import json
import os
import re
import secrets
import shutil
import socket
import sys
import ssl
import threading
import time
from pathlib import Path

from aiohttp import ClientSession, ClientTimeout, web

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.append(str(Path(__file__).resolve().parent.parent))      # musiplex_server: how names are written on Windows
import pair_code  # noqa: E402

EVERY = float(os.environ.get("MUSIPLEX_PAIR_EVERY") or 15)                      # seconds between looks at the other server
SETTLE_NS = 3_000_000_000       # files changed in the last 3 s aren't offered yet (still being written)
GONE_LIFE = 30 * 86400          # remember deletions this long
MOST = 12                       # backups one main server takes
FOLDS = os.name == "nt" or sys.platform == "darwin"   # "Song" and "song" are the same file here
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


def on_tailnet(ip) -> bool:
    """Is this one of the addresses Tailscale gives out? (Tests: this computer itself.)"""
    try:
        return ipaddress.IPv4Address(ip) in pair_code.TAILNET or (TEST and str(ip).startswith("127."))
    except ValueError:
        return False


def tail_ip() -> str | None:
    """This device's Tailscale address, while Tailscale is on (no packet is sent)."""
    if TEST and os.environ.get("MUSIPLEX_PAIR_TAILNET"):
        return os.environ["MUSIPLEX_PAIR_TAILNET"]
    return pair_code.tail_ip()


def tail_url(url) -> bool:
    """http is only ever used inside Tailscale, which encrypts it."""
    m = re.fullmatch(r"http://(\d{1,3}(?:\.\d{1,3}){3}):(\d{1,5})", str(url or ""))
    return bool(m) and on_tailnet(m.group(1)) and 0 < int(m.group(2)) < 65536


def lan_url(ip: str | None, port) -> str | None:
    return f"https://{ip}:{int(port)}" if ip and port else None


def good_lan_url(url) -> bool:
    """An address the other server may tell us it has moved to: https on a home-network address."""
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
    ip, port, once = pair_code.read(code, lan_ip())
    if TEST and os.environ.get("MUSIPLEX_PAIR_MAIN"):
        ip = os.environ["MUSIPLEX_PAIR_MAIN"].split("://", 1)[1].rsplit(":", 1)[0]
    return ip, port, once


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


def safe(rel: str) -> bool:
    return bool(rel) and not rel.startswith("/") and ".." not in rel.split("/") and "\\" not in rel


def port_of(address) -> int:
    """The port in https://name:8444 (443 when there's none)."""
    end = str(address or "").split("://", 1)[-1].split("/", 1)[0].rpartition(":")[2]
    return int(end) if end.isdigit() else 443


class Node:
    """node.json: this server's own part (never copied): main or backup, its address, the other one."""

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

    def save(self):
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
    def tailnet(self) -> bool:
        """Reached over Tailscale (4.4), not through ports on the router."""
        return self.db.get("net") == "tailscale"

    @property
    def peer(self) -> dict | None:
        """The main server (on a backup), or the first backup (on the main server)."""
        p = self.db.get("peer")
        return p if p and p.get("url") and p.get("secret") else None

    @property
    def peers(self) -> list[dict]:
        """Every other server this one copies from (4.1): `peer`, then `others`."""
        return [p for p in [self.db.get("peer"), *(self.db.get("others") or [])] if p and p.get("url") and p.get("secret")]

    def set_peers(self, peers: list[dict]):
        """The first one stays under `peer`, where versions before 4.1 look for it."""
        self.db["others"] = peers[1:]
        if peers:
            self.db["peer"] = peers[0]
        else:
            self.db.pop("peer", None)

    @property
    def id(self) -> str:
        """This server's own name for itself, so joining again replaces its place instead of taking a new one."""
        if not self.db.get("id"):
            self.db["id"] = secrets.token_hex(8)
            self.save()
        return self.db["id"]

    def own_url(self) -> str | None:
        """How the other server reaches this one at home right now (it changes with the Wi‑Fi)."""
        if self.tailnet:
            return f"http://{self.db['tail_ip']}:{self.db['tail_port']}"
        port = self.db.get("https_port") if self.backup else self.db.get("lan_port")
        return lan_url(lan_ip(), port)

    def moved(self, url, peer: dict | None = None) -> bool:
        """The other server says it's at a new home-network address (a new Wi‑Fi, or a new
        address from the router): use that from now on."""
        peer = peer or self.peer
        tail = bool(peer) and tail_url(peer["url"])
        if not peer or not (tail_url(url) if tail else good_lan_url(url)) or url == peer["url"]:
            return False
        peer["url"] = url
        if tail:
            peer["public"] = url
        self.save()
        print(f"The other server is now at {url}.", flush=True)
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


class Link:
    """How it's going with one other server (in memory only)."""

    def __init__(self):
        self.ok = 0.0            # last copied from it
        self.seen = 0.0          # it last asked this one something
        self.error = ""
        self.via_public = False  # its home address didn't answer last time: try the public one
        self.fails = 0
        self.next = 0.0          # when to ask it again
        self.merges = False      # it puts accounts together (4.1.1), instead of the newest file winning
        self.strong = False      # it can read passwords kept the stronger way (4.2)
        self.shield = False      # it asks for the second step, and knows the page's cookie (4.4.1)
        self.accounts = 0        # its accounts.json that was put together with ours last

    @property
    def heard(self) -> float:
        return max(self.ok, self.seen)


class Pair:
    """Keeps this server and the others the same."""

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
        self.links: dict[str, Link] = {}
        self.last_error = ""            # something wrong here (no room, no certificate yet, a busy port)
        self.scanned: tuple | None = None
        self.scanning = threading.Lock()
        self.moved: set[str] = set()    # people whose server has to start again (their accounts changed)
        self.refused: dict[str, tuple[int, float]] = {}   # files this disk didn't take, and when to try again
        self.tail_open = False
        self.asked = -99.0              # when the others were last asked for a sign-in this one doesn't know

    def link(self, peer: dict) -> Link:
        return self.links.setdefault(peer["secret"], Link())

    def strong(self) -> bool:
        """Every paired server can read a password kept the 4.2 way."""
        return all(self.link(p).strong for p in self.node.peers)

    def shield(self) -> bool:
        """Every paired server is 4.4.1 or newer."""
        return all(self.link(p).shield for p in self.node.peers)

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

    def path(self, rel: str) -> Path:
        """Where a file is on this disk (Windows can't write every name as it is)."""
        if os.name == "nt":
            from musiplex_server import disk_name
            rel = disk_name(rel)
        return self.data / rel

    def keep_time(self, rel: str, target: Path, mtime: int):
        """Gives a copy the original's time. Windows keeps times less exactly than Linux, and on Windows and a
        Mac "Song" and "song" are one file: what it's really called and when it's from are remembered,
        or the copy would look older than the original and be copied again, for ever (4.4)."""
        os.utime(target, ns=(mtime, mtime))
        kept = target.stat().st_mtime_ns
        times = self.index.setdefault("times", {})
        if kept != mtime:
            times[rel] = [kept, mtime]
        else:
            times.pop(rel, None)
        if FOLDS:
            self.index.setdefault("names", {})[rel.casefold()] = rel

    def scan(self) -> dict[str, list[int]]:
        files: dict[str, list[int]] = {}
        times, called = self.index.get("times", {}), self.index.get("names", {})
        if os.name == "nt":
            from musiplex_server import real_name
        else:
            real_name = str
        root = str(self.data)
        for folder, dirs, names in os.walk(root):
            dirs[:] = [d for d in dirs if not d.startswith(".")]
            for n in names:
                full = os.path.join(folder, n)
                rel = os.path.relpath(full, root).replace(os.sep, "/")
                rel = real_name(rel)
                if called:
                    rel = called.get(rel.casefold(), rel)
                if skipped(rel):
                    continue
                try:
                    st = os.stat(full)
                except OSError:
                    continue
                kept = times.get(rel)
                files[rel] = [kept[1] if kept and kept[0] == st.st_mtime_ns else st.st_mtime_ns, st.st_size]
        return files

    def local(self, age: float = 0) -> tuple[dict, dict]:
        """Files here now, and what was deleted here (noticed by comparing with the last look). A look
        from the last `age` seconds will do: with several servers asking, one look answers them all."""
        with self.scanning:
            if self.scanned and time.monotonic() - self.scanned[0] < age:
                return self.scanned[1], self.scanned[2]
            began = time.monotonic()
            files, gone = self._look()
            self.scanned = (began, files, gone)
            return files, gone

    def _look(self) -> tuple[dict, dict]:
        files = self.scan()
        gone = self.index["gone"]
        t = now_ns()
        for rel in self.index["files"]:
            if rel not in files and rel not in gone:
                gone[rel] = t
        for rel in files:
            gone.pop(rel, None)
        for rel in [r for r, v in gone.items() if t - v > GONE_LIFE * 1_000_000_000]:
            del gone[rel]
        self.index = {"files": {r: v[0] for r, v in files.items()}, "gone": gone,
                      "times": {r: v for r, v in self.index.get("times", {}).items() if r in files},
                      "names": {k: r for k, r in self.index.get("names", {}).items() if r in files}}
        self._save_index()
        return files, gone

    # ---- answering the other server

    def allowed(self, request, secret: str | None) -> bool:
        given = request.headers.get("X-Musiplex-Pair", "")
        return bool(secret) and bool(given) and hmac.compare_digest(given.encode(), secret.encode())

    async def guard(self, request) -> web.Response | None:
        self.node.load()
        for peer in self.node.peers:
            if self.allowed(request, peer["secret"]):
                self.node.moved(request.headers.get("X-Musiplex-Pair-Url"), peer)
                pid = request.headers.get("X-Musiplex-Pair-Id", "")
                if not peer.get("id") and pid.isalnum() and len(pid) <= 32:    # paired before 4.1, updated since
                    peer["id"] = pid
                    self.node.save()
                self.link(peer).seen = time.time()
                request["peer"] = peer
                return None
        if (wait := await self.cloud.slow_down(request)):
            return web.json_response({"error": wait}, status=429)
        self.cloud.failed(request)
        self.cloud.wrong(request)
        return web.json_response({"error": "not paired"}, status=403)

    async def hello(self, request):
        """The backup joining: checks the one-time code's secret, then both switch to a long one."""
        self.node.load()
        body = await self.cloud.body(request)
        if (wait := await self.cloud.slow_down(request)):            # before looking at the code (4.1)
            return web.json_response({"error": wait}, status=429)
        pairing = self.node.db.get("pairing") or {}
        url = str(body.get("url", ""))
        code_ok = (pairing.get("secret") and time.time() < pairing.get("until", 0)
                   and hmac.compare_digest(str(body.get("code", "")).encode(), pairing["secret"].encode())
                   and pairing.get("usedBy") in (None, url.rstrip("/")))
        if not code_ok:
            self.cloud.failed(request)
            self.cloud.wrong(request)
            return web.json_response({"error": "That pairing code isn't this server's current one: it's from an "
                                               "older pairing, or more than an hour old. Make a new one on this server "
                                               "(musiplex-cloud pair, or Add a Backup in Musiplex Server)."}, status=403)
        secret = str(body.get("secret", ""))
        try:
            port = int(body.get("port", 0))
        except (TypeError, ValueError):
            port = 0
        tail = self.node.tailnet
        if not (tail_url(url) if tail else url.startswith("https://") or TEST) or not 0 < port < 65536 or len(secret) < 40:
            return web.json_response({"error": "The backup sent an incomplete request. Update Musiplex on it and try again."}, status=400)
        # A server before 4.2 can't read passwords kept the 4.2 way: signing in there would say "wrong password".
        if body.get("strong") is not True and any("n" in (u.get("password") or {}) for u in self.accounts.users.values()):
            return web.json_response({"error": "The computer you're adding has an older Musiplex Server. Update it there first "
                                               "(Musiplex Server > Updates), then add it again."}, status=409)
        mine = self.public()
        if not mine:
            return web.json_response({"error": "Set this server's address first: musiplex-cloud address https://YOUR-ADDRESS"}, status=400)
        url = url.rstrip("/")
        pid = str(body.get("id") or "")
        pid = pid if pid.isalnum() and len(pid) <= 32 else ""
        # Joining again (the same device, or at the same address) keeps its place; anything else is one more.
        rest = [p for p in self.node.peers if not (pid and p.get("id") == pid) and p["url"] != url]
        if len(rest) >= MOST:
            return web.json_response({"error": f"This server already has {MOST} backups. Take one out first: musiplex-cloud unpair PORT"}, status=409)
        # Over Tailscale each server has an address of its own, so there are no ports to hand out.
        # Each backup has its own outside port: the one it asked for, or the next one that's free.
        taken = {port_of(p.get("public")) for p in rest} | {443}
        asked = port
        while port in taken or port > 65535:
            port = port + 1 if port < 65535 else 1024
        public = f"https://{domain_of(mine)}" + ("" if port == 443 else f":{port}")
        if TEST and body.get("public"):
            public = str(body["public"])
        if tail:
            public = url
        pairing["usedBy"] = url                      # the same backup can try again within the hour
        self.node.db["pairing"] = pairing
        self.node.db.update(role="main", public=mine)
        self.node.set_peers(rest + [{"url": url, "domain": domain_of(mine), "secret": secret, "public": public,
                                     **({"id": pid} if pid else {})}])
        self.node.save()
        self.list_servers(mine)
        return web.json_response({"domain": domain_of(mine), "public": mine, "yours": public, "asked": asked})

    def list_servers(self, mine: str):
        """Every address, for the apps to switch between (copied to the backups with the accounts)."""
        s = self.accounts.settings
        s["servers"] = [mine] + [p["public"].rstrip("/") for p in self.node.peers if p.get("public")]
        s.setdefault("id_root", str(self.data))
        self.accounts.save()

    def cluster(self, peer: dict) -> list[dict]:
        """The main server's other backups, for this one, with the secret those two share."""
        if self.node.backup or not peer.get("id"):
            return []
        mesh = self.node.db.setdefault("mesh", {})
        out, new = [], False
        for p in self.node.peers:
            if p is peer or not p.get("id") or p["id"] == peer["id"]:
                continue
            key = "|".join(sorted((p["id"], peer["id"])))
            if key not in mesh:
                mesh[key], new = secrets.token_urlsafe(48), True
            out.append({"id": p["id"], "url": p["url"], "domain": p["domain"], "public": p.get("public"), "secret": mesh[key]})
        if new:
            self.node.save()
        return out

    def meet(self, cluster):
        """On a backup: the other backups, as the main server lists them now."""
        if not self.node.backup or not isinstance(cluster, list):
            return
        have = {p.get("id"): p for p in self.node.db.get("others") or []}
        others = []
        for c in cluster[:MOST]:
            if not (isinstance(c, dict) and all(isinstance(c.get(k), str) for k in ("id", "url", "domain", "secret", "public"))):
                continue
            if self.node.tailnet:
                if not tail_url(c["url"]) or c["public"] != c["url"]:
                    continue
            if len(c["secret"]) < 40 or not (TEST or self.node.tailnet or good_lan_url(c["url"])) or c["domain"] != self.node.peer["domain"]:
                continue
            old = have.get(c["id"])
            # It tells this one its own new address itself: the main server's may be older.
            url = old["url"] if old and old.get("told") == c["url"] else c["url"]
            others.append({**{k: c[k] for k in ("id", "domain", "secret", "public")}, "url": url, "told": c["url"]})
        if others != (self.node.db.get("others") or []):
            self.node.db["others"] = others
            self.node.save()
            print(f"This account has {len(others) + 2} servers now.", flush=True)

    async def manifest(self, request):
        if (no := await self.guard(request)):
            return no
        files, gone = await asyncio.get_running_loop().run_in_executor(None, self.local, 5)
        ready = now_ns() - SETTLE_NS
        return web.json_response({"files": {r: v for r, v in list(files.items()) if v[0] < ready}, "gone": dict(gone),
                                  "free": shutil.disk_usage(self.data).free, "url": self.node.own_url(), "merges": True, "strong": True, "shield": True,
                                  **({} if self.node.backup else {"cluster": self.cluster(request["peer"])})})

    async def file(self, request):
        if (no := await self.guard(request)):
            return no
        rel = request.query.get("p", "")
        if not safe(rel) or skipped(rel):
            return web.json_response({"error": "no"}, status=404)
        path = self.path(rel)
        if not path.is_file():
            return web.json_response({"error": "gone"}, status=404)
        return web.FileResponse(path, headers={"Cache-Control": "no-store"})

    async def cert(self, request):
        if (no := await self.guard(request)):
            return no
        if self.node.backup:                # its copy, for another backup that joined while the main server is off
            try:
                found = tuple(f.read_text(encoding="utf-8") for f in self.node.tls)
            except OSError:
                found = None
        else:
            found = find_cert(domain_of(self.public() or ""))
        if not found:
            return web.json_response({"error": "no certificate yet"}, status=404)
        return web.json_response({"cert": found[0], "key": found[1]})

    async def status(self, request):
        """For the owner's Settings: is the other server there?"""
        s = self.cloud.who(request)
        if not s:
            return web.json_response({"error": "signed out"}, status=401)
        now = self.servers_now()
        peer = self.node.peer
        link = self.link(peer) if peer else None
        return web.json_response({"paired": bool(peer), "role": "backup" if self.node.backup else "main",
                                  "other": peer.get("public") if peer else None, "servers": now,
                                  "lastSync": link.ok or None if link else None,
                                  "problem": self.last_error or (link.error if link else "") or None})

    def servers_now(self) -> list[dict]:
        """Every server of this account, the main one first, each with whether it's up: this one is (it's
        answering); another is if it was heard from in the last minute (they ask each other every 15 s)."""
        self.node.load()
        backup = self.node.backup
        mine = {"address": self.public() or "", "role": "backup" if backup else "main", "online": True, "here": True}
        others = []
        for i, p in enumerate(self.node.peers):
            heard = self.link(p).heard
            others.append({"address": p.get("public") or "", "role": "main" if backup and i == 0 else "backup",
                           "online": time.time() - heard < 60, "here": False, "seen": heard or None})
        if not backup:
            return [mine, *others]
        return others[:1] + sorted([mine, *others[1:]], key=lambda x: port_of(x["address"]))

    def routes(self, r):
        r.add_post("/pair/hello", self.hello)
        r.add_get("/pair/manifest", self.manifest)
        r.add_get("/pair/file", self.file)
        r.add_get("/pair/cert", self.cert)
        r.add_get("/account/pair", self.status)

    # ---- asking the other server

    def public(self) -> str | None:
        self.node.load()
        return self.node.db.get("public") or self.accounts.settings.get("public")

    async def ask(self, peer: dict, path: str, **kw):
        assert self.http
        # At home first; when that doesn't answer (it moved to another Wi‑Fi or address), its
        # address on the internet, through the router. Whichever works tells us its new home address.
        base = peer.get("public") if self.link(peer).via_public and peer.get("public") else peer["url"]
        url = base.rstrip("/") + path
        extra = {} if url.startswith("http://") else {"ssl": client_ssl(), "server_hostname": peer["domain"]}
        headers = {"X-Musiplex-Pair": peer["secret"], "X-Musiplex-Pair-Id": self.node.id}
        if not url.startswith("http://"):
            headers["Host"] = peer["domain"]           # the main server's Caddy answers only its address
        if (mine := self.node.own_url()):
            headers["X-Musiplex-Pair-Url"] = mine
        return self.http.get(url, headers=headers, **extra, **kw)

    async def fetch(self, peer: dict, rel: str, mtime: int, size: int) -> bool | None:
        """True: copied. None: it was the same as ours (only the time differed). False: didn't work."""
        target = self.path(rel)
        if shutil.disk_usage(self.data).free < size + (2 << 30):      # always keep 2 GB free
            self.last_error = "Not enough space here to copy everything from the other server."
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
            try:
                target.parent.mkdir(parents=True, exist_ok=True)
                if target.is_file() and target.stat().st_size == tmp.stat().st_size and same(target, tmp):
                    self.keep_time(rel, target, mtime)
                    return None
                if rel == "accounts.json":
                    os.chmod(tmp, 0o600)
                os.replace(tmp, target)
                self.keep_time(rel, target, mtime)
            except OSError as e:           # in use (Windows), or a name this disk can't have: the rest still goes on
                self.refused[rel] = (mtime, time.time() + (60 if isinstance(e, PermissionError) else 3600))
                print(f"Couldn't write {rel} here ({e.strerror or e}).", flush=True)
                return False
            return True
        finally:
            tmp.unlink(missing_ok=True)

    async def pull(self, peer: dict) -> set[str]:
        """Copies what another server has newer and removes what it deleted. Returns the
        accounts whose files changed (their servers restart, to read them)."""
        async with await self.ask(peer, "/pair/manifest", timeout=ClientTimeout(total=60)) as r:
            if r.status != 200:
                raise RuntimeError(f"the other server said {r.status}")
            theirs = await r.json()
        self.node.moved(theirs.get("url"), peer)
        if self.node.backup and peer is self.node.peer:
            self.meet(theirs.get("cluster"))
        restart, self.moved = self.moved, set()
        link = self.link(peer)
        link.merges = theirs.get("merges") is True
        link.strong = theirs.get("strong") is True
        link.shield = theirs.get("shield") is True
        listed = theirs.get("files", {}).get("accounts.json")
        if link.merges and listed and listed[0] != link.accounts:
            restart |= await self.join_accounts(peer, listed[0]) or set()
        files, gone = await asyncio.get_running_loop().run_in_executor(None, self.local, 5)
        touched: set[str] = set()
        changed = False
        # Where "Song" and "song" are one file: of two there, the first is kept; one that was renamed isn't deleted.
        here = {rel.casefold(): rel for rel in files} if FOLDS else {}
        there = {rel.casefold() for rel in theirs.get("files", {})} if FOLDS else set()
        for rel, (mtime, size) in theirs.get("files", {}).items():
            if not safe(rel) or skipped(rel) or (link.merges and rel == "accounts.json"):
                continue
            if gone.get(rel, 0) >= mtime:                  # deleted here after they last changed it
                continue
            mine = files.get(rel)
            if mine and mine[0] >= mtime:
                continue
            if FOLDS and not mine:
                twin = here.setdefault(rel.casefold(), rel)
                if twin != rel and twin in theirs["files"]:
                    continue
            no = self.refused.get(rel)
            if no and no[0] == mtime and time.time() < no[1]:
                continue
            got = await self.fetch(peer, rel, mtime, size)
            self.scanned = None                            # the last look is out of date now
            if got is not False:
                changed = True
                gone.pop(rel, None)
                self.index["files"][rel] = mtime
                if got:
                    touched.add(rel)
        for rel, when in theirs.get("gone", {}).items():
            if not safe(rel) or skipped(rel) or (link.merges and rel == "accounts.json"):
                continue
            mine = files.get(rel)
            if mine and mine[0] < when:
                self.scanned = None
                if FOLDS and rel.casefold() in there:      # only its capitals changed: it's the same file here
                    self.index["files"].pop(rel, None)
                    continue
                try:
                    self.path(rel).unlink(missing_ok=True)
                except OSError:                            # playing right now (Windows): at a later look
                    continue
                gone[rel] = when
                self.index["files"].pop(rel, None)
                touched.add(rel)
                changed = True
        if changed:
            self.index["gone"] = gone
            self._save_index()
            shown = sorted(touched)
            if shown:
                print(f"From the other server: {len(shown)} change(s): {', '.join(shown[:5])}{' …' if len(shown) > 5 else ''}", flush=True)
        return restart | {rel.split("/")[1] for rel in touched if rel.startswith("users/") and rel.count("/") >= 2}

    async def join_accounts(self, peer: dict, mtime: int = 0) -> set[str] | None:
        """Puts another server's people and sign-ins together with ours (4.1.1)."""
        async with await self.ask(peer, "/pair/file", params={"p": "accounts.json"}, timeout=ClientTimeout(total=20)) as r:
            if r.status != 200:
                return None
            other = json.loads(await r.read())
        self.accounts.sync()
        ours = self.accounts.stamp() or 0
        main = ("theirs" if peer is self.node.peer or peer.get("id") == self.node.peer.get("id") else None) if self.node.backup else "ours"
        moved = self.accounts.merge(other, newer=mtime > ours, main=main)
        if mtime:
            self.link(peer).accounts = mtime
        if moved is not None:
            self.scanned = None
        return moved

    async def ask_accounts(self) -> bool:
        """Someone's key isn't known here: asks the other servers at once, instead of at the next look
        (they may have signed in there seconds ago). At most every 5 seconds, whoever asks. True: something was new."""
        if time.monotonic() - self.asked < 5:
            return False
        self.asked = time.monotonic()
        new = False
        for peer in list(self.node.peers):
            if self.link(peer).merges and time.time() - self.link(peer).ok < 120:
                try:
                    moved = await asyncio.wait_for(self.join_accounts(peer), 4)
                    if moved is not None:
                        new = True
                        self.moved |= moved
                except Exception:
                    continue
        return new

    async def get_cert(self) -> bool:
        """The backup keeps a copy of the main server's certificate, and uses a renewed one at once.
        With none yet and the main server off, another backup's copy does."""
        got = None
        for peer in self.node.peers if not self.cert_seen else self.node.peers[:1]:
            try:
                async with await self.ask(peer, "/pair/cert", timeout=ClientTimeout(total=20)) as r:
                    if r.status == 200:
                        got = await r.json()
                        break
            except Exception:
                continue
        if not got:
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
        whether the other server answers. Nothing secret."""
        folder = os.environ.get("MUSIPLEX_STATUS_DIR")
        if not folder:
            return
        peer = self.node.peer
        link = self.link(peer) if peer else Link()
        status = {"role": "backup" if self.node.backup else "main", "paired": bool(peer),
                  "other": peer.get("public") if peer else None, "otherHome": peer.get("url") if peer else None,
                  "lastSync": link.ok or None, "problem": self.last_error or link.error or None, "at": time.time(),
                  "servers": [{"address": p.get("public"), "home": p.get("url"), "role": "main" if self.node.backup and i == 0 else "backup",
                               "online": time.time() - self.link(p).heard < 60, "lastSync": self.link(p).ok or None}
                              for i, p in enumerate(self.node.peers)]}
        if self.node.tailnet:
            status["tailscale"] = tail_ip() == self.node.db.get("tail_ip")
        if self.node.backup and peer and self.node.db.get("https_port") and not self.https_open:
            status["serving"] = False
            status["problem"] = ("Not taking over yet: it needs a copy of the main server's certificate, which it "
                                 "gets as soon as the main server is reachable. " + (self.last_error or "")).strip()
        try:
            tmp = Path(folder) / "pair.json.tmp"
            tmp.write_text(json.dumps(status))
            os.chmod(tmp, 0o644)
            tmp.replace(Path(folder) / "pair.json")
        except OSError:
            pass

    async def loop(self):
        last_cert = 0.0
        while True:
            self.node.load()
            mine = self.public()
            if not self.node.backup and mine and self.node.db.get("role") == "main" and "others" in self.node.db:
                listed = [mine] + [p["public"].rstrip("/") for p in self.node.peers if p.get("public")]
                if self.accounts.settings.get("servers") != listed:      # a backup was taken out (unpair)
                    self.list_servers(mine)
            self.node.load()
            if self.node.peer and self.node.backup and time.time() - last_cert > 3600:
                if await self.get_cert():
                    last_cert = time.time()
            for peer in list(self.node.peers):               # one at a time, so nothing is copied twice at once
                link = self.link(peer)
                if time.time() < link.next:
                    continue
                try:
                    for name in await self.pull(peer):
                        b = self.cloud.backends.get(name)
                        if b:                                  # reads the new files when it's next needed
                            self.cloud.backends.pop(name, None)
                            await b.stop()
                    link.ok, link.error, link.via_public, link.fails, link.next = time.time(), "", False, 0, 0.0
                except Exception as e:                          # it's off or away: try again soon
                    link.error = f"Can't reach the other server ({type(e).__name__})."
                    link.via_public = not link.via_public       # next time, the other way
                    link.fails += 1
                    # One that stays off is asked once a minute, so it doesn't hold up the others.
                    link.next = time.time() + (60 if link.fails > 8 and len(self.node.peers) > 1 else 0)
            await self.open_tailnet()
            self.write_status()
            await asyncio.sleep(EVERY)

    async def open_tailnet(self):
        """Answers on this server's Tailscale address, and on no other (4.4). Tailscale may start later
        than this does, or be turned off for a while: tried again at every look."""
        if not self.node.tailnet or not self.runner:
            return
        ip, port = self.node.db.get("tail_ip"), int(self.node.db.get("tail_port") or 8780)
        on = tail_ip() == ip
        if on and not self.tail_open:
            try:
                await web.TCPSite(self.runner, ip, port).start()
            except OSError as e:
                self.last_error = f"Can't answer on Tailscale's address yet ({e.strerror or e})."
                return
            self.tail_open = True
            print(f"Tailscale: this server is at http://{ip}:{port}", flush=True)
        off = "Tailscale is off on this computer, so nobody can reach this server. Turn it on."
        if not on:
            self.last_error = off
        elif self.last_error == off or self.last_error.startswith("Can't answer on Tailscale"):
            self.last_error = ""

    # ---- the backup's own HTTPS

    def https_context(self) -> ssl.SSLContext | None:
        cert_file, key_file = self.node.tls
        if not cert_file.exists():
            return None
        ctx = ssl.create_default_context(ssl.Purpose.CLIENT_AUTH)
        # The same as Caddy at the main server: TLS 1.3 (4.4.1), or 1.2 as well for Android 8 and 9.
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2 if (self.data / ".tls12").exists() else ssl.TLSVersion.TLSv1_3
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
        await self.open_tailnet()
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
        raise SystemExit("This is a backup server. Run pair on your main server.")
    if node.tailnet:
        ip, port = node.db["tail_ip"], node.db["tail_port"]
        if tail_ip() != ip:
            raise SystemExit("Tailscale is off on this computer (or has a new address: then run musiplex-cloud tailscale again). Turn it on and try again.")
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
    if not node.tailnet:
        node.db["lan_port"] = port
    node.save()
    print("Pairing code for your backup server (works for an hour):\n")
    print("   " + make_code(ip, port, secret) + "\n")
    print(pair_code.NOTE)
    print(f"It points to this server at {ip}, port {port}. On the backup, run its setup and choose")
    print("\"a backup for my first server\", then type this code.")


def tailscale_command(accounts, port: int):
    """On the main server: reached over Tailscale from now on, instead of through the router."""
    node = Node(accounts.data)
    if node.backup:
        raise SystemExit("This is a backup server. Run this on your main server; then add this one again with a new code.")
    ip = tail_ip()
    if not ip:
        raise SystemExit("Tailscale isn't on here. Install it from tailscale.com/download, sign in, turn it on, and run this again.")
    url = f"http://{ip}:{port}"
    again = not node.tailnet and node.peers
    if again:                                   # they were reached at home by certificate: each joins again
        node.set_peers([])
        node.db.pop("mesh", None)
    node.db.update(role="main", net="tailscale", tail_ip=ip, tail_port=port, public=url)
    node.save()
    accounts.settings["public"] = url
    accounts.settings["servers"] = [url] + [p["public"] for p in node.peers if p.get("public")]
    accounts.save()
    print(f"This server is at {url}, for your own devices with Tailscale on. Nothing to set on the router.")
    if again:
        print("Add each backup again: musiplex-cloud pair here, and its code on the backup.")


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


async def join_async(data: Path, code: str, url: str, port: int, https_port: int, confirm,
                     domain: str | None = None) -> str:
    ip, main_port, once = read_code(code)
    secret = secrets.token_urlsafe(48)
    node = Node(data)
    tail = on_tailnet(ip)
    main_url = f"{'http' if tail else 'https'}://{ip}:{main_port}"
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
    body = {"code": once, "secret": secret, "url": url, "port": port, "id": node.id, "strong": True}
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
    if tail:
        at = url.rsplit("//", 1)[1].rsplit(":", 1)
        node.db.update(net="tailscale", tail_ip=at[0], tail_port=int(at[1]))
    else:
        node.db.pop("net", None)
    node.db.update(role="backup", public=public, https_port=None if tail else https_port, others=[],
                   peer={"url": main_url, "domain": domain, "secret": secret, "public": got["public"]})
    node.save()
    return public


def join_command(data: Path, code: str, url: str | None, port: int, https_port: int, yes: bool = False,
                 expect: str | None = None, here: int = 8780):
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
    try:
        tail = on_tailnet(read_code(code)[0])
    except ValueError as e:
        raise SystemExit(str(e))
    if tail and not url:
        mine = tail_ip()
        if not mine:
            raise SystemExit("That code is from a server on Tailscale, and Tailscale isn't on here. Install it from "
                             "tailscale.com/download, sign in with the same account, turn it on, and try again.")
        url = f"http://{mine}:{here}"
    ip = lan_ip()
    url = url or (f"https://{ip}:{https_port}" if ip else None)
    if not url:
        raise SystemExit("Couldn't find this device's home-network address. Give it: --url https://192.168.1.30:8443")
    try:
        public = asyncio.run(join_async(data, code, url, port, https_port, confirm, expect))
    except ValueError as e:
        raise SystemExit(str(e))
    except (OSError, asyncio.TimeoutError) as e:
        if tail:
            raise SystemExit(f"Couldn't reach the main server ({e}). Is it on, with Tailscale on there and here, "
                             "signed in with the same account?")
        raise SystemExit(f"Couldn't reach the main server ({e}). Is it on, on the same home network (a "
                         "Wi‑Fi repeater with its own network can keep them apart), and is the code right?")
    if tail:
        print(f"Joined. This backup is at {public}, over Tailscale. Nothing to set on the router.")
        return
    if port_of(public) != port and not TEST:
        print(f"Port {port} is another backup's, so this one is on port {port_of(public)}.")
    print(f"Joined. This backup will be at {public} once your router forwards that port here.")


def servers_command(data: Path):
    """Every server of this account, as this one knows it."""
    node = Node(data)
    print(f"{'This server':<14} {node.db.get('public') or '(no address yet)'}  ({'backup' if node.backup else 'main'})")
    for i, p in enumerate(node.peers):
        print(f"{'Main server' if node.backup and i == 0 else 'Backup':<14} {p.get('public')}  (at home: {p['url']})")
    if not node.peers:
        print("No backups yet. Add one: musiplex-cloud pair")


def unpair_command(data: Path, which: str):
    """On the main server: takes a backup out. It keeps its copy, but nothing new goes to it and the
    apps stop using it. The running server notices by itself."""
    node = Node(data)
    if node.backup:
        raise SystemExit("This is a backup server. Run unpair on your main server.")
    if node.tailnet:                 # they all have the same port: by address
        ip = which.split("://", 1)[-1].split(":", 1)[0].strip()
        gone = [p for p in node.peers if ip and str(p.get("public")).split("://", 1)[-1].split(":", 1)[0] == ip]
    else:
        port = port_of(which if ":" in which else f"x:{which}")
        gone = [p for p in node.peers if port_of(p.get("public")) == port]
    if not gone or not which.strip():
        raise SystemExit(f"No backup has that {'address' if node.tailnet else 'port'}. See them all: musiplex-cloud servers")
    ids = {p.get("id") for p in gone}
    node.set_peers([p for p in node.peers if p not in gone])
    node.db["mesh"] = {k: v for k, v in (node.db.get("mesh") or {}).items() if not ids & set(k.split("|"))}
    node.save()
    print(f"{gone[0].get('public')} is out. You can turn it off{'' if node.tailnet else ' and remove its router rule'}.")
