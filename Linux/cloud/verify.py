#!/usr/bin/env python3
"""Checks a Musiplex Online server the way a stranger would (4.4.1), and says what's fine and what isn't.

    musiplex-cloud verify                    on the server: what listens here, the firewall, and its own address
    python3 verify.py https://NAME[:PORT]    from anywhere (best: from outside your home, on another network)

It only looks: no passwords are tried, nothing is changed. Needs only Python itself."""
from __future__ import annotations

import base64
import http.client
import json
import os
import re
import secrets
import shutil
import socket
import ssl
import subprocess
import sys
import urllib.parse
import warnings
from pathlib import Path

warnings.filterwarnings("ignore", category=DeprecationWarning)       # asking for an old TLS is the point
bad = 0
CA = os.environ.get("MUSIPLEX_PAIR_CA")            # tests: a made-up certificate authority


def say(good: bool | None, what: str, more: str = ""):
    global bad
    bad += good is False
    print(f"  {'✓' if good else '✗' if good is False else '–'} {what}" + (f"\n      {more}" if more and not good else ""), flush=True)


def context(version=None) -> ssl.SSLContext:
    ctx = ssl.create_default_context()
    if CA:
        ctx.load_verify_locations(CA)
    if version:
        ctx.minimum_version = ctx.maximum_version = version
    return ctx


class Server:
    def __init__(self, url: str, at: str | None = None):
        u = urllib.parse.urlsplit(url)
        self.url, self.https, self.host = url.rstrip("/"), u.scheme == "https", u.hostname or ""
        self.port, self.at = u.port or (443 if self.https else 80), at or self.host

    def open(self, port: int | None = None, tls: bool | None = None, version=None, timeout=8):
        s = socket.create_connection((self.at, port or self.port), timeout)
        if self.https if tls is None else tls:
            s = context(version).wrap_socket(s, server_hostname=self.host)
        return s

    def ask(self, path: str, method="GET", body: bytes | None = None, port: int | None = None, tls: bool | None = None, **headers):
        """(status, headers in small letters, the start of the answer)"""
        c = http.client.HTTPConnection(self.host, port or self.port, timeout=10)
        c.sock = self.open(port, tls)
        try:
            c.request(method, path, body, {"User-Agent": "MusiplexCheck", **{k.replace("_", "-"): v for k, v in headers.items()}})
            r = c.getresponse()
            return r.status, {k.lower(): v for k, v in r.getheaders()}, r.read(20000)
        finally:
            c.close()

    def upgrade(self, origin: str | None = None, message: str | None = None) -> tuple[int, str]:
        """Opens a live link: the status, and what the server says back to `message` ('' when it hangs up)."""
        s = self.open()
        try:
            s.sendall(("GET /ws HTTP/1.1\r\n" f"Host: {self.host}{'' if self.port in (80, 443) else ':' + str(self.port)}\r\n"
                       "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n"
                       f"Sec-WebSocket-Key: {base64.b64encode(secrets.token_bytes(16)).decode()}\r\n"
                       + (f"Origin: {origin}\r\n" if origin else "") + "\r\n").encode())
            f = s.makefile("rb")
            status = int((f.readline().split() + [b"0", b"0"])[1])
            while f.readline().strip():
                pass
            if status != 101 or message is None:
                return status, ""
            data, mask = message.encode(), secrets.token_bytes(4)
            s.sendall(bytes([0x81, 0x80 | len(data)]) + mask + bytes(b ^ mask[i % 4] for i, b in enumerate(data)))
            head = f.read(2)
            return status, f.read(head[1] & 127).decode(errors="replace") if len(head) == 2 and head[0] & 15 == 1 else ""
        finally:
            s.close()


def outside(server: Server):
    print(f"From the network: {server.url}")
    try:
        status, head, text = server.ask("/ping")
    except (OSError, http.client.HTTPException) as e:
        say(False, "answers", f"{type(e).__name__}: {e}. (Some routers can't reach their own address from inside: try from another network.)")
        return
    say(status == 200 and text == b"musiplex", "answers, with a certificate that's right" if server.https else "answers", f"it said {status}")
    if server.https:
        say("max-age" in head.get("strict-transport-security", ""), "HSTS: browsers never go back to plain HTTP")
        for version, name in ((ssl.TLSVersion.TLSv1_1, "TLS 1.1"), (ssl.TLSVersion.TLSv1_2, "TLS 1.2")):
            try:
                server.open(version=version).close()
                took = True
            except (OSError, ValueError):
                took = False
            if name == "TLS 1.2" and took:
                say(None, "TLS 1.2 is let in as well (for Android 8 and 9: musiplex-cloud tls12 off)")
            else:
                say(not took, f"{name} is refused")
        if server.port == 443:
            try:
                status, head, _ = server.ask("/ping", port=80, tls=False)
                say(status in (301, 308) and head.get("location", "").startswith("https://"), "plain HTTP only sends you to HTTPS", f"it said {status}")
            except (OSError, http.client.HTTPException):
                say(True, "plain HTTP isn't answered")
    say(not re.search(r"aiohttp|python|caddy/\d", head.get("server", ""), re.I), "doesn't say which programs it runs", head.get("server", ""))
    for path in ("/account/me", "/account/security", "/account/devices", "/catalog", "/file/x.mp3", "/art/x", "/library/files", "/stats"):
        status, _, _ = server.ask(path)
        say(status == 401, f"{path} needs a sign-in", f"it said {status}")
    status, _, _ = server.ask("/file/x.mp3?t=s1.9999999999.0000000000000000.0000000000000000000000000000000000000000")
    say(status == 401, "a made-up key for songs is refused", f"it said {status}")
    status, _, _ = server.ask("/account/invite", "POST", b"{}", Origin="https://evil.example", Content_Type="application/json")
    say(status == 403, "another website can't ask for anything", f"it said {status} (a server before 4.5?)")
    _, head, _ = server.ask("/ping", Origin="https://evil.example")
    say("access-control-allow-origin" not in head, "nor read what's here")
    status, _ = server.upgrade(origin="https://evil.example")
    say(status == 403, "a live link from another website is refused", f"it said {status}")
    status, said = server.upgrade(message='{"type":"hello","token":"made-up"}')
    say(status == 101 and '"denied"' in said or status in (401, 403), "a live link without a sign-in is refused", f"{status} {said[:80]}")
    for port, what in ((8780, "Musiplex's inside port"), (22, "remote sign-in (SSH)"), (2019, "Caddy's remote control"), (3306, "MySQL"),
                       (5432, "PostgreSQL"), (6379, "Redis"), (2375, "Docker")):
        if port == server.port:
            continue
        try:
            socket.create_connection((server.at, port), 2).close()
            if at_home(server):
                say(None, f"port {port} ({what}) answers here at home; look from another network too")
            else:
                say(None if port == 22 else False, f"port {port} ({what}) is reachable", "It should answer only on the server itself.")
        except OSError:
            say(True, f"port {port} ({what}) can't be reached")


def at_home(server: Server) -> bool:
    import ipaddress
    try:
        return not ipaddress.ip_address(socket.gethostbyname(server.at)).is_global
    except (OSError, ValueError):
        return False


def inside():
    """On the server: which programs wait for connections, and from where."""
    print("On this computer")
    got = ""
    if shutil.which("ss"):
        got = subprocess.run(["ss", "-Htlnp"], capture_output=True, text=True).stdout
        rows = [(p[3], (re.search(r'\(\("([^"]+)', line) or [None, "?"])[1]) for line in got.splitlines() if len(p := line.split()) > 3]
    elif shutil.which("lsof"):
        got = subprocess.run(["lsof", "-nP", "-iTCP", "-sTCP:LISTEN"], capture_output=True, text=True).stdout
        rows = [(p[8], p[0]) for line in got.splitlines()[1:] if len(p := line.split()) > 8]
    else:
        say(None, "what listens here can't be shown (no ss or lsof)")
        return
    split = lambda a: (a.rsplit(":", 1)[0].strip("[]").split("%")[0], a.rsplit(":", 1)[1])
    local = lambda h: h.startswith("127.") or h in ("::1", "localhost", "::ffff:127.0.0.1")
    wide = sorted({(int(port), who) for a, who in rows for h, port in [split(a)] if not local(h) and port.isdigit()})
    ours = {int(port) for a, _ in rows for h, port in [split(a)] if local(h) and port.isdigit()}
    say(8780 not in {p for p, _ in wide}, "Musiplex itself answers only this computer (HTTPS is in front of it)" if 8780 in ours else
        "Musiplex itself isn't open to the network", "port 8780 is open to other computers. (Right only if you use Tailscale instead of ports.)")
    print("    Open to other computers: " + (", ".join(f"{p} ({w})" for p, w in wide) or "nothing"))
    try:
        fw = json.loads(Path(os.environ.get("MUSIPLEX_FIREWALL_STATUS", "/run/musiplex-firewall.json")).read_text(encoding="utf-8"))
        say(bool(fw.get("active")), f"the firewall is on: from the internet, only {', '.join(map(str, fw.get('ports') or [])) or 'nothing'}"
            + (f" and SSH ({', '.join(map(str, fw['ssh']))})" if fw.get("ssh") else ""), fw.get("problem") or "sudo musiplex-firewall on")
        print(f"    Tries it blocked: {fw.get('blocked', 0)}")
    except (OSError, ValueError):
        say(None, "Musiplex's firewall isn't here (it's for Linux). On Windows and a Mac the system has its own; on Android no other port is open by itself")


def main(args: list[str], local: bool = False) -> int:
    if local or not args:
        inside()
    for url in args:
        if not re.match(r"https?://", url):
            url = "https://" + url
        outside(Server(url, os.environ.get("MUSIPLEX_VERIFY_AT")))
    print(f"\n{bad} thing{'s' if bad != 1 else ''} to look at." if bad else "\nAll as it should be.")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
