"""What keeps a Musiplex Online server safe from strangers (4.4.1): how much anyone may ask for, who is
turned away for a while, codes for two-step sign-in, short-lived keys for songs and covers, and a log.

Only Python's own library, so it's the same on Linux, Windows, a Mac and Android."""
from __future__ import annotations

import base64
import hashlib
import hmac
import ipaddress
import json
import os
import re
import secrets
import struct
import time
import urllib.parse
from pathlib import Path


# ---------------------------------------------------------------- how much, how fast

class Meter:
    """So many a second, with room for a burst. One for each kind of thing that's counted."""

    def __init__(self, rate: float, burst: float, most: int = 20000):
        self.rate, self.burst, self.most = rate, burst, most
        self.left: dict[str, tuple[float, float]] = {}

    def take(self, who: str, times: float = 1) -> bool:
        """`times`: this one may do that many times as much (a home, where many devices share an address)."""
        t = time.monotonic()
        left, at = self.left.get(who, (self.burst * times, t))
        left = min(self.burst * times, left + (t - at) * self.rate * times)
        if who not in self.left and len(self.left) >= self.most:
            self.tidy()
            if len(self.left) >= self.most:          # a flood from everywhere: the oldest make room
                del self.left[next(iter(self.left))]
        self.left[who] = (max(0.0, left - 1), t)
        return left >= 1

    def tidy(self):
        t = time.monotonic()
        for who in [w for w, (left, at) in self.left.items() if left + (t - at) * self.rate >= self.burst]:
            del self.left[who]


# ---------------------------------------------------------------- which pages may connect

def trusted_page(origin: str | None, ours: set[str]) -> bool:
    """May the page at this Origin talk to the server? This server's own page, and the Musiplex apps:
    Android's page comes from a file, Windows' and Linux' from the computer itself. Apps that aren't a
    page send no Origin (and anything that isn't a browser can leave it out or make it up), so this
    only keeps other websites from using someone's browser. Everyone still has to sign in."""
    if not origin or origin in ("null", "file://"):
        return True
    try:
        host = (urllib.parse.urlsplit(origin).hostname or "").lower()
    except ValueError:
        return False
    if host in ours or host == "localhost":
        return bool(host)
    try:
        return not ipaddress.ip_address(host).is_global       # a home server's page, at home or on Tailscale
    except ValueError:
        return False


# ---------------------------------------------------------------- two-step sign-in (TOTP, RFC 6238)

STEP = 30


def totp(key: str, step: int) -> str:
    mac = hmac.new(base64.b32decode(key), struct.pack(">Q", step), hashlib.sha1).digest()
    at = mac[-1] & 15
    return f"{(struct.unpack('>I', mac[at:at + 4])[0] & 0x7FFFFFFF) % 1000000:06d}"


def new_key() -> str:
    return base64.b32encode(secrets.token_bytes(20)).decode()


def key_link(key: str, name: str, server: str) -> str:
    """What an authenticator app reads from the square code."""
    label = urllib.parse.quote(f"Musiplex:{name}@{server}" if server else f"Musiplex:{name}", safe=":@")
    return f"otpauth://totp/{label}?secret={key}&issuer=Musiplex"


def code_step(key: str, code: str, used: int, t: float | None = None) -> int | None:
    """Which half minute this code is for: now, or one to either side (clocks differ). Each works once."""
    if not re.fullmatch(r"\d{6}", code):
        return None
    here, found = int((time.time() if t is None else t) // STEP), None
    for step in (here - 1, here, here + 1):
        if hmac.compare_digest(totp(key, step), code) and step > used:
            found = step
    return found


def recovery_codes(n: int = 8) -> list[str]:
    letters = "ABCDEFGHJKMNPQRSTVWXYZ23456789"       # none that look alike
    return ["-".join("".join(secrets.choice(letters) for _ in range(5)) for _ in range(2)) for _ in range(n)]


def recovery_print(code: str) -> str:
    """Only this is kept. (49 random bits, and few tries: nobody can go through them all.)"""
    return hashlib.sha256(("musiplex recovery " + re.sub(r"[^A-Z0-9]", "", code.upper())).encode()).hexdigest()


# ---------------------------------------------------------------- short-lived keys for songs and covers

class Tickets:
    """A song or a cover is asked for by its address, which can end up in a log or a history. So what's in
    there isn't the device's key: it only opens songs and covers, for half a day to a day, and stops
    working when the device signs out. (The same one all through each half day, so covers stay cached.)"""

    WINDOW = 12 * 3600

    def __init__(self, data: Path):
        file = data / ".ticket-key"
        try:
            self.secret = file.read_bytes()
        except OSError:
            self.secret = b""
        if len(self.secret) < 32:
            self.secret = secrets.token_bytes(32)
            try:
                fd = os.open(file, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
                with os.fdopen(fd, "wb") as f:
                    f.write(self.secret)
            except OSError:
                pass                                  # until the next restart, then

    def seal(self, until: int, key: str) -> str:
        return hmac.new(self.secret, f"{until} {key}".encode(), hashlib.sha256).hexdigest()[:40]

    def make(self, key: str) -> tuple[str, int]:
        """For the device whose sign-in has this fingerprint: the ticket, and when it ends."""
        until = (int(time.time()) // self.WINDOW + 2) * self.WINDOW
        return f"s1.{until}.{key[:16]}.{self.seal(until, key)}", until

    def key(self, ticket: str, keys) -> str | None:
        """Whose it is, among the sign-ins there are now."""
        part = ticket.split(".")
        if len(part) != 4 or part[0] != "s1" or not re.fullmatch(r"\d{1,12}", part[1]) or int(part[1]) < time.time():
            return None
        for k in keys:
            if k[:16] == part[2] and hmac.compare_digest(self.seal(int(part[1]), k).encode(), part[3].encode()):
                return k
        return None


# ---------------------------------------------------------------- the log

class Audit:
    """<data>/.audit.log: a line of JSON for each thing worth knowing afterwards. Who (an account's name, an
    address), what and when. Never a password, a code or a key. The same thing over and over is one line a
    minute with a count, so nobody can fill the disk with it."""

    BIGGEST, KEEP, AT_ONCE = 5 << 20, 3, 2000

    def __init__(self, data: Path):
        self.file = data / ".audit.log"
        self.more: dict[tuple, int] = {}

    def note(self, event: str, source: str = "", user: str | None = None, **more):
        k = (event, source, user or "")
        if k not in self.more and len(self.more) >= self.AT_ONCE:
            k = (event, "many addresses", "")
        if k in self.more:
            self.more[k] += 1
            return
        self.more[k] = 0
        self.write([self.line(k, more)])

    @staticmethod
    def line(k: tuple, more: dict) -> str:
        row = {"at": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "event": k[0]}
        row.update({name: v for name, v in (("from", k[1]), ("user", k[2])) if v})
        return json.dumps({**row, **{name: v[:120] if isinstance(v, str) else v for name, v in more.items()}}, ensure_ascii=True)

    def flush(self):
        """Once a minute."""
        self.write([self.line(k, {"times": n}) for k, n in self.more.items() if n])
        self.more.clear()

    def write(self, lines: list[str]):
        if not lines:
            return
        try:
            if self.file.exists() and self.file.stat().st_size > self.BIGGEST:
                for n in range(self.KEEP - 1, 0, -1):
                    old = self.file.with_name(f"{self.file.name}.{n}")
                    if old.exists():
                        old.replace(self.file.with_name(f"{self.file.name}.{n + 1}"))
                self.file.replace(self.file.with_name(f"{self.file.name}.1"))
            fd = os.open(self.file, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
            with os.fdopen(fd, "a", encoding="utf-8") as f:
                f.write("\n".join(lines) + "\n")
        except OSError:
            pass                                      # a full disk must not stop the music


# ---------------------------------------------------------------- passwords

COMMON = set("""password passw0rd p@ssword p@ssw0rd qwerty qwertyuiop qwerty123 1q2w3e4r 1q2w3e4r5t 1qaz2wsx zaq12wsx abc123 abcd1234
letmein welcome admin administrator iloveyou monkey dragon sunshine princess football baseball superman batman trustno1 master
shadow michael jennifer jordan charlie starwars whatever freedom computer internet samsung google spotify musiplex music musica
changeme secret default login access hello killer pokemon naruto asdfghjkl zxcvbnm mustang cheese summer winter spring autumn
liverpool chelsea arsenal barcelona manchester blink182 metallica nirvana""".split())


def weak(password: str, *about: str) -> bool:
    """One of those that are tried first: a well-known word with a few numbers or signs, one thing over and
    over, a row on the keyboard, or the person's own name."""
    p = password.lower()
    if len(set(p)) < 5:
        return True
    core = re.sub(r"^[^a-z]+|[^a-z]+$", "", p)
    if p in COMMON or core in COMMON or core in {a.lower() for a in about if a} or p in {a.lower() for a in about if a}:
        return True
    for row in ("01234567890123456789", "09876543210987654321", "qwertyuiopasdfghjklzxcvbnm", "abcdefghijklmnopqrstuvwxyz"):
        if p in row:
            return True
    return any(len(p) % n == 0 and p == p[:n] * (len(p) // n) for n in range(1, 5))
