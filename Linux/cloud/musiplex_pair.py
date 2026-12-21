"""Two Musiplex Online servers that cover for each other (3.2).

A main server and a backup (any mix of Android and Linux, usually both at home) keep the same
accounts, sign-ins, music, playlists and history. Each copies what the other has newer, every
few seconds, over HTTPS with the main server's certificate (so it's encrypted even at home).
The apps know both addresses and switch to the other one by themselves when one stops answering.

- The main server is the one the router sends ports 80 and 443 to. Caddy gets its certificate.
- The backup is reached on a second port of the same address (e.g. yourname.duckdns.org:8444).
  It has no Caddy: this program serves HTTPS itself with a copy of the main server's certificate.

Pairing:  musiplex-cloud pair            (on the main server) shows a code, good for an hour
          musiplex-cloud join CODE ...   (on the backup; the setup does this for you)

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
import secrets
import shutil
import socket
import sys
import ssl
import time
from pathlib import Path

from aiohttp import ClientSession, ClientTimeout, web

sys.path.insert(0, str(Path(__file__).resolve().parent))
import pair_code  # noqa: E402

EVERY = 15                      # seconds between looks at the other server
SETTLE_NS = 3_000_000_000       # files changed in the last 3 s aren't offered yet (still being written)
GONE_LIFE = 30 * 86400          # remember deletions this long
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


def safe(rel: str) -> bool:
    return bool(rel) and not rel.startswith("/") and ".." not in rel.split("/") and "\\" not in rel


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
    def peer(self) -> dict | None:
        p = self.db.get("peer")
        return p if p and p.get("url") and p.get("secret") else None

    def own_url(self) -> str | None:
        """How the other server reaches this one at home right now (it changes with the Wi‑Fi)."""
        port = self.db.get("https_port") if self.backup else self.db.get("lan_port")
        return lan_url(lan_ip(), port)

    def moved(self, url) -> bool:
        """The other server says it's at a new home-network address (a new Wi‑Fi, or a new
        address from the router): use that from now on."""
        peer = self.peer
        if not peer or not good_lan_url(url) or url == peer["url"]:
            return False
        peer["url"] = url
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


class Pair:
    """Keeps this server and the other one the same."""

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
        self.last_ok = 0.0
        self.last_error = ""
        self.via_public = False         # the home address didn't answer last time: try the public one
        self.peer_seen = 0.0            # the other server last asked this one something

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

    def local(self) -> tuple[dict, dict]:
        """Files here now, and what was deleted here (noticed by comparing with the last look)."""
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
        self.index = {"files": {r: v[0] for r, v in files.items()}, "gone": gone}
        self._save_index()
        return files, gone

    # ---- answering the other server

    def allowed(self, request, secret: str | None) -> bool:
        given = request.headers.get("X-Musiplex-Pair", "")
        return bool(secret) and bool(given) and hmac.compare_digest(given.encode(), secret.encode())

    async def guard(self, request) -> web.Response | None:
        self.node.load()
        peer = self.node.peer
        if peer and self.allowed(request, peer["secret"]):
            self.node.moved(request.headers.get("X-Musiplex-Pair-Url"))
            self.peer_seen = time.time()
            return None
        if (wait := await self.cloud.slow_down(request)):
            return web.json_response({"error": wait}, status=429)
        self.cloud.failed(request)
        return web.json_response({"error": "not paired"}, status=403)

    async def hello(self, request):
        """The backup joining: checks the one-time code's secret, then both switch to a long one."""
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
        public = f"https://{domain_of(mine)}" + ("" if port == 443 else f":{port}")
        if TEST and body.get("public"):
            public = str(body["public"])
        pairing["usedBy"] = url.rstrip("/")          # the same backup can try again within the hour
        self.node.db["pairing"] = pairing
        self.node.db.update(role="main", public=mine,
                            peer={"url": url.rstrip("/"), "domain": domain_of(mine), "secret": secret, "public": public})
        self.node.save()
        s = self.accounts.settings
        s["servers"] = [mine, public.rstrip("/")]
        s.setdefault("id_root", str(self.data))
        self.accounts.save()
        return web.json_response({"domain": domain_of(mine), "public": mine, "yours": public})

    async def manifest(self, request):
        if (no := await self.guard(request)):
            return no
        files, gone = await asyncio.get_running_loop().run_in_executor(None, self.local)
        ready = now_ns() - SETTLE_NS
        return web.json_response({"files": {r: v for r, v in files.items() if v[0] < ready}, "gone": gone,
                                  "free": shutil.disk_usage(self.data).free, "url": self.node.own_url()})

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
        """For the owner's Settings: is the other server there?"""
        s = self.cloud.who(request)
        if not s:
            return web.json_response({"error": "signed out"}, status=401)
        self.node.load()
        peer = self.node.peer
        return web.json_response({"paired": bool(peer), "role": "backup" if self.node.backup else "main",
                                  "other": peer.get("public") if peer else None,
                                  "lastSync": self.last_ok or None, "problem": self.last_error or None})

    def servers_now(self) -> list[dict]:
        """This server and the other one, each with whether it's up: this one is (it's answering); the
        other one is if it was heard from in the last minute (the backup asks every 15 s)."""
        self.node.load()
        mine = {"address": self.public() or "", "role": "backup" if self.node.backup else "main", "online": True, "here": True}
        peer = self.node.peer
        if not peer:
            return [mine]
        heard = max(self.last_ok, self.peer_seen)
        other = {"address": peer.get("public") or "", "role": "main" if self.node.backup else "backup",
                 "online": time.time() - heard < 60, "here": False, "seen": heard or None}
        return [mine, other] if not self.node.backup else [other, mine]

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

    async def ask(self, path: str, **kw):
        peer = self.node.peer
        assert peer and self.http
        # At home first; when that doesn't answer (it moved to another Wi‑Fi or address), its
        # address on the internet, through the router. Whichever works tells us its new home address.
        base = peer.get("public") if self.via_public and peer.get("public") else peer["url"]
        url = base.rstrip("/") + path
        extra = {} if url.startswith("http://") else {"ssl": client_ssl(), "server_hostname": peer["domain"]}
        headers = {"X-Musiplex-Pair": peer["secret"]}
        if not url.startswith("http://"):
            headers["Host"] = peer["domain"]           # the main server's Caddy answers only its address
        if (mine := self.node.own_url()):
            headers["X-Musiplex-Pair-Url"] = mine
        return self.http.get(url, headers=headers, **extra, **kw)

    async def fetch(self, rel: str, mtime: int, size: int) -> bool | None:
        """True: copied. None: it was the same as ours (only the time differed). False: didn't work."""
        target = self.data / rel
        if shutil.disk_usage(self.data).free < size + (2 << 30):      # always keep 2 GB free
            self.last_error = "Not enough space here to copy everything from the other server."
            return False
        incoming = self.node.dir / "incoming"
        incoming.mkdir(parents=True, exist_ok=True)
        tmp = incoming / secrets.token_hex(8)
        try:
            async with await self.ask("/pair/file", params={"p": rel}) as r:
                if r.status != 200:
                    return False
                with open(tmp, "wb") as f:
                    async for chunk in r.content.iter_chunked(1 << 16):
                        f.write(chunk)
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

    async def pull(self) -> set[str]:
        """Copies what the other server has newer and removes what it deleted. Returns the
        accounts whose files changed (their servers restart, to read them)."""
        async with await self.ask("/pair/manifest", timeout=ClientTimeout(total=60)) as r:
            if r.status != 200:
                raise RuntimeError(f"the other server said {r.status}")
            theirs = await r.json()
        self.node.moved(theirs.get("url"))
        files, gone = await asyncio.get_running_loop().run_in_executor(None, self.local)
        touched: set[str] = set()
        changed = False
        for rel, (mtime, size) in theirs.get("files", {}).items():
            if not safe(rel) or skipped(rel):
                continue
            if gone.get(rel, 0) >= mtime:                  # deleted here after they last changed it
                continue
            mine = files.get(rel)
            if mine and mine[0] >= mtime:
                continue
            got = await self.fetch(rel, mtime, size)
            if got is not False:
                changed = True
                gone.pop(rel, None)
                self.index["files"][rel] = mtime
                if got:
                    touched.add(rel)
        for rel, when in theirs.get("gone", {}).items():
            if not safe(rel) or skipped(rel):
                continue
            mine = files.get(rel)
            if mine and mine[0] < when:
                (self.data / rel).unlink(missing_ok=True)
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
        return {rel.split("/")[1] for rel in touched if rel.startswith("users/") and rel.count("/") >= 2}

    async def get_cert(self) -> bool:
        """The backup keeps a copy of the main server's certificate, and uses a renewed one at once."""
        try:
            async with await self.ask("/pair/cert", timeout=ClientTimeout(total=20)) as r:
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
        whether the other server answers. Nothing secret."""
        folder = os.environ.get("MUSIPLEX_STATUS_DIR")
        if not folder:
            return
        peer = self.node.peer
        status = {"role": "backup" if self.node.backup else "main", "paired": bool(peer),
                  "other": peer.get("public") if peer else None, "otherHome": peer.get("url") if peer else None,
                  "lastSync": self.last_ok or None, "problem": self.last_error or None, "at": time.time()}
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
            if self.node.peer:
                try:
                    if self.node.backup and time.time() - last_cert > 3600:
                        if await self.get_cert():
                            last_cert = time.time()
                    for name in await self.pull():
                        b = self.cloud.backends.get(name)
                        if b:                                  # reads the new files when it's next needed
                            self.cloud.backends.pop(name, None)
                            await b.stop()
                    self.last_ok, self.last_error = time.time(), ""
                    self.via_public = False
                except Exception as e:                          # the other one is off or away: try again soon
                    self.last_error = f"Can't reach the other server ({type(e).__name__})."
                    self.via_public = not self.via_public       # next time, the other way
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
        raise SystemExit("This is a backup server. Run pair on your main server.")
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
    body = {"code": once, "secret": secret, "url": url, "port": port}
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
    node.db.update(role="backup", public=public, https_port=https_port,
                   peer={"url": main_url, "domain": domain, "secret": secret, "public": got["public"]})
    node.save()
    return public


def join_command(data: Path, code: str, url: str | None, port: int, https_port: int, yes: bool = False,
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
    print(f"Joined. This backup will be at {public} once your router forwards that port here.")
