#!/usr/bin/env python3
"""Musiplex Server: the app for a Musiplex Online server on a Linux computer (3.3).

Before setup, it asks the setup's questions in a window and runs setup-linux.sh for you (the
computer asks for your password once, in its own password box). After setup, it's in the app
menu as "Musiplex Server": is it running, which one it is (first server or backup), whether the
other server answers, and buttons to restart it, invite someone, add a backup or update it.

The server itself is a background service: it runs whether this window is open or not, and starts
when the computer turns on.

Only the Python standard library: it runs before anything else is installed. The window is a page
on 127.0.0.1 with a secret in its address, in a browser's app mode (Chromium, Chrome, Brave, Edge,
Vivaldi) or in the default browser.

    python3 server_app.py                       (the app menu's shortcut does this)
    python3 server_app.py --source DIR          a downloaded copy of Musiplex to set up or update from
    python3 server_app.py --no-window --port N --token T   (tests: no window, a fixed address)
"""

from __future__ import annotations

import argparse
import base64
import glob
import hashlib
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import urllib.request
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import pair_code  # noqa: E402
DEST = Path("/opt/musiplex")
INFO = DEST / "server-info.json"
FIREWALL = Path("/run/musiplex-firewall.json")
STATUS = Path("/run/musiplex-cloud/pair.json")
SERVICE = Path("/etc/systemd/system/musiplex-cloud.service")
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
NAME_RULE = re.compile(r"^[a-z0-9][a-z0-9_.-]{1,23}$")       # the same as musiplex_cloud.py
EMAIL_RULE = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")
RELEASES = "https://api.github.com/repos/Mozaix/Musiplex/releases/latest"
DOWNLOADS = "https://github.com/Mozaix/Musiplex/releases/download/"


def pairing_code(typed: str) -> str | None:
    """The pairing code as typed: spaces, dashes, lower case, and O/I/L for 0/1 are all fine (the same
    as musiplex_pair.read_code). None if it isn't a whole code; ValueError for a typo."""
    return pair_code.tidy(typed)


def version_of(root: Path) -> str | None:
    try:
        m = re.search(r'^VERSION = "([^"]+)"', (root / "Linux" / "musiplex_server.py").read_text(encoding="utf-8"), re.M)
        return m.group(1) if m else None
    except OSError:
        return None


def newer(a: str | None, b: str | None) -> bool:
    def parts(v):
        return [int(x) for x in re.findall(r"\d+", v or "")] or [0]
    return parts(a) > parts(b)


def lan_ip() -> str | None:
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("192.0.2.1", 9))
            return s.getsockname()[0]
    except OSError:
        return None


def wifi_name() -> str | None:
    if not shutil.which("nmcli"):
        return None
    try:
        out = subprocess.run(["nmcli", "-t", "-f", "active,ssid", "dev", "wifi"], capture_output=True,
                             text=True, timeout=4).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    for line in out.splitlines():
        if line.startswith("yes:"):
            return line[4:].replace("\\:", ":") or None
    return None


def active(unit: str) -> bool:
    try:
        return subprocess.run(["systemctl", "is-active", "--quiet", unit], timeout=5).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def answers_ping() -> bool:
    try:
        with urllib.request.urlopen("http://127.0.0.1:8780/ping", timeout=2) as r:
            return r.read().strip() == b"musiplex"
    except OSError:
        return False


def read_json(path: Path) -> dict:
    try:
        got = json.loads(path.read_text(encoding="utf-8"))
        return got if isinstance(got, dict) else {}
    except (OSError, ValueError):
        return {}


def firewall_state() -> dict:
    """What musiplex-firewall last wrote (firewall.py); no rules, nothing secret."""
    s = read_json(FIREWALL)
    return {k: s.get(k) for k in ("on", "active", "ports", "open", "ssh", "problem", "blocked")} if s else {}


def as_root(cmd: list[str]) -> list[str]:
    """Root is needed to install the service and run musiplex-cloud: the computer's own password box."""
    if os.geteuid() == 0:
        return cmd
    if shutil.which("pkexec"):
        return ["pkexec", *cmd]
    raise RuntimeError("This computer has no password box for apps (pkexec, from polkit). Run the setup in a "
                       "terminal instead:  sudo bash " + str(HERE / "setup-linux.sh"))


def check_download(data: bytes, digest: str | None):
    """GitHub lists each file's fingerprint (4.2): a damaged or swapped download is never opened."""
    if digest and digest.startswith("sha256:") and hashlib.sha256(data).hexdigest() != digest[7:].lower():
        raise ValueError("The download doesn't match what GitHub listed, so it wasn't opened. Try again in a few minutes.")


class Job:
    """The setup (or an update), running in the background while the window shows its progress."""

    def __init__(self):
        self.lines: list[str] = []
        self.running = False
        self.code: int | None = None
        self.lock = threading.Lock()

    def start(self, cmd: list[str], cleanup: Path | None, env: dict | None = None):
        with self.lock:
            if self.running:
                raise RuntimeError("The setup is already running.")
            self.lines, self.running, self.code = [], True, None
        threading.Thread(target=self._run, args=(cmd, cleanup, env), daemon=True).start()

    def start_fn(self, fn):
        """A setup done in Python (Windows): fn(say) prints its steps with say(line)."""
        with self.lock:
            if self.running:
                raise RuntimeError("The setup is already running.")
            self.lines, self.running, self.code = [], True, None

        def go():
            try:
                fn(lambda line: self.lines.append(str(line)))
                self.code = 0
            except Exception as e:                            # noqa: BLE001 (shown in the window)
                self.lines.append(str(e))
                self.code = 1
            finally:
                self.running = False
        threading.Thread(target=go, daemon=True).start()

    def _run(self, cmd, cleanup, env):
        try:
            p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                 text=True, errors="replace", env=env, cwd="/")
            for line in p.stdout:
                self.lines.append(ANSI.sub("", line.rstrip("\n")))
            self.code = p.wait()
        except Exception as e:                                # noqa: BLE001 (shown in the window)
            self.lines.append(str(e))
            self.code = 1
        finally:
            if cleanup:
                shutil.rmtree(cleanup, ignore_errors=True)
            if self.code in (126, 127) and cmd[:1] == ["pkexec"] and len(self.lines) < 3:
                self.lines.append("The password wasn't given, so nothing was changed.")
            self.running = False


class App:
    def __init__(self, source: Path | None):
        self.source = source if source and (source / "Linux" / "cloud" / "setup-linux.sh").exists() else None
        self.job = Job()
        self.fresh: Path | None = None         # a newer download for the setup to use
        self.restart_into: Path | None = None  # set after that download: the app restarts from it
        self.seen = time.time() + 90          # the window has a while to open before the first hello
        self.token = secrets.token_urlsafe(18)

    def state(self) -> dict:
        info = read_json(INFO)
        installed = SERVICE.exists() and bool(info)
        status = read_json(STATUS) if installed else {}
        here = lan_ip()
        src_version = version_of(self.source) if self.source else None
        role = status.get("role") or info.get("role")
        return {
            "installed": installed,
            "half": SERVICE.exists() and not info,           # a setup that stopped partway (e.g. a wrong code)
            "running": installed and active("musiplex-cloud") and answers_ping(),
            "service": installed and active("musiplex-cloud"),
            "caddy": installed and role == "main" and active("musiplex-caddy"),
            "role": role,
            "domain": info.get("domain"),
            "net": info.get("net") or "ports",
            "tailscale": pair_code.tail_ip(),
            "outside": info.get("outside"),
            "httpsPort": info.get("https_port"),
            "httpPort": info.get("http_port"),
            "lanAtSetup": info.get("lan"),
            "lan": here,
            "wifi": wifi_name(),
            "version": info.get("version"),
            "sourceVersion": src_version,
            "canUpdate": bool(installed and src_version and newer(src_version, info.get("version"))),
            "canSetup": bool(self.source),
            "laptop": bool(glob.glob("/sys/class/power_supply/BAT*")),
            "awake": installed and active("musiplex-awake"),
            "paired": status.get("paired"),
            "other": status.get("other"),
            "otherHome": status.get("otherHome"),
            "servers": status.get("servers"),
            "firewall": firewall_state() if installed else None,
            "lastSync": status.get("lastSync"),
            "problem": status.get("problem"),
            "serving": status.get("serving", True),
            "statusAt": status.get("at"),
            "now": time.time(),
            "job": {"running": self.job.running, "code": self.job.code, "lines": len(self.job.lines)},
        }

    # ---- the setup

    def setup(self, a: dict):
        if not self.source:
            raise ValueError("Open the Musiplex download (Set Up Musiplex Server) to set up or update.")
        role = "backup" if a.get("role") == "backup" else "main"
        keep: dict[str, str] = {"role": role, "awake": "yes" if a.get("awake", True) else "no",
                                "net": "tailscale" if a.get("net") == "tailscale" else "ports"}
        tailscale = keep["net"] == "tailscale"
        if tailscale and not pair_code.tail_ip():
            raise ValueError("Tailscale isn't on here yet. Install it from tailscale.com/download, sign in, turn it on, and try again.")
        if not a.get("resume") and not tailscale:
            sub = re.sub(r"\.duckdns\.org$", "", str(a.get("sub", "")).strip().lower())
            if not re.fullmatch(r"[a-z0-9-]+", sub):
                raise ValueError("Type the DuckDNS name you picked (letters, numbers and dashes).")
            token = str(a.get("token", "")).strip()
            if not re.fullmatch(r"[0-9a-f-]{36}", token):
                raise ValueError("That doesn't look like a DuckDNS token (36 letters, numbers and dashes, at the top of duckdns.org).")
            keep.update(sub=sub, token=token)
        if role == "main" and not a.get("resume"):
            owner = str(a.get("owner", "")).strip().lower()
            if not NAME_RULE.match(owner):
                raise ValueError("Pick a name of 2–24 lowercase letters or numbers (dots, dashes and _ are fine too).")
            password = str(a.get("password", ""))
            if len(password) < 10 or len(password) > 200:
                raise ValueError("Use at least 10 characters for the password.")
            if "\n" in password or "\r" in password:
                raise ValueError("The password can't have a line break in it.")
            email = str(a.get("email", "")).strip().lower()
            if email and not EMAIL_RULE.match(email):
                raise ValueError("That doesn't look like an email address.")
            keep.update(owner=owner, password=password, email=email)
        if role == "backup":
            typed = str(a.get("code", "")).strip()
            code = pairing_code(typed)
            if not code:
                raise ValueError("That pairing code isn't complete. It's 16 letters and numbers, like "
                                 "7K3Q-D2XM-9APB-40RT, from Add a Backup (or musiplex-cloud pair) on your first server."
                                 if typed else "Type the pairing code from your first server (Add a Backup, or musiplex-cloud pair).")
            if tailscale != (len(code) == 24):
                raise ValueError("That code is from a server that " + ("uses router ports: choose that in step 2." if tailscale else
                                                                       "uses Tailscale: choose Tailscale in step 2."))
            keep["code"] = code
            outside = str(a.get("outside", "") or "8444").strip()
            if not outside.isdigit() or not 0 < int(outside) < 65536:
                raise ValueError("The outside port is a number, like 8444.")
            keep["outside"] = outside
        for k, v in keep.items():
            if "\n" in v or "\r" in v:
                raise ValueError(f"The {k} can't have a line break in it.")
        folder = Path(tempfile.mkdtemp(prefix="musiplex-setup-"))
        answers = folder / "answers"
        fd = os.open(answers, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write("".join(f"{k}={v}\n" for k, v in keep.items()))
        script = self.source / "Linux" / "cloud" / "setup-linux.sh"
        cmd = as_root([shutil.which("bash") or "/bin/bash", str(script), "--answers", str(answers)])
        self.job.start(cmd, folder)

    def latest(self) -> dict:
        """The newest Musiplex on GitHub, and whether it's newer than this server's."""
        req = urllib.request.Request(RELEASES, headers={"User-Agent": "MusiplexServer", "Accept": "application/vnd.github+json"})
        try:
            with urllib.request.urlopen(req, timeout=15) as r:
                rel = json.loads(r.read())
        except (OSError, ValueError) as e:
            raise ValueError(f"Couldn't reach GitHub to check for updates ({getattr(e, 'reason', e)}).")
        version = str(rel.get("tag_name", "")).lstrip("v")
        asset = next((a for a in rel.get("assets", [])
                      if re.fullmatch(r"Musiplex-[0-9.]+-Linux-Server\.run", str(a.get("name", "")))), {})
        url = asset.get("browser_download_url")
        mine = read_json(INFO).get("version") or version_of(self.source or DEST) or version_of(DEST)
        return {"version": version, "mine": mine, "newer": bool(url) and newer(version, mine),
                "url": url, "digest": asset.get("digest"), "page": rel.get("html_url")}

    def download_newest(self, install: bool = True):
        """Downloads the newest Linux server from GitHub and installs it (the same as the Update button).
        install=False (during the setup): the setup then uses the new download."""
        if self.job.running:
            raise ValueError("The setup is already running.")
        info = self.latest()
        url = info["url"]
        if not url or not str(url).startswith(DOWNLOADS):
            raise ValueError("The newest release has no Linux server download yet. Try again in a few minutes.")
        folder = Path(tempfile.mkdtemp(prefix="musiplex-new-"))
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "MusiplexServer"})
            with urllib.request.urlopen(req, timeout=120) as r:
                data = r.read(64 << 20)
            check_download(data, info["digest"])
            mark = data.find(b"\n__PAYLOAD__\n")
            if mark < 0:
                raise ValueError("That download wasn't a Musiplex server.")
            payload = folder / "payload.tgz"
            payload.write_bytes(data[mark + len(b"\n__PAYLOAD__\n"):])
            with tarfile.open(payload) as tar:
                for m in tar.getmembers():          # only Musiplex's own files, nowhere else
                    if m.name.startswith("/") or ".." in Path(m.name).parts or not (m.isfile() or m.isdir()):
                        raise ValueError("That download had something unexpected in it.")
                tar.extractall(folder)
            payload.unlink()
            source = folder / "Musiplex"
            if version_of(source) != info["version"]:
                raise ValueError("That download wasn't the version GitHub listed.")
            for path in [folder, *folder.rglob("*")]:
                os.chmod(path, 0o755 if path.is_dir() else 0o644)
        except OSError as e:
            shutil.rmtree(folder, ignore_errors=True)
            raise ValueError(f"The download didn't finish ({getattr(e, 'reason', e)}). Try again.")
        except (ValueError, tarfile.TarError) as e:
            shutil.rmtree(folder, ignore_errors=True)
            raise ValueError(str(e))
        if self.fresh:                                      # an earlier download, not used
            shutil.rmtree(self.fresh, ignore_errors=True)
        previous, self.source = self.source, source
        if not install:
            self.fresh = folder
            new_app = source / "Linux" / "cloud" / "server_app.py"
            if "--reopened" in new_app.read_text(errors="replace"):
                self.restart_into = source       # this window switches to the new download's app
            return info["version"]
        try:
            self.update(cleanup_extra=folder)
        except Exception:
            self.source = previous
            shutil.rmtree(folder, ignore_errors=True)
            raise
        return info["version"]

    def update(self, cleanup_extra: Path | None = None):
        """The same setup from a newer download: it keeps every answer from the first time."""
        if not self.source:
            raise ValueError("Open the new Musiplex download (Set Up Musiplex Server) to update.")
        folder = cleanup_extra or Path(tempfile.mkdtemp(prefix="musiplex-setup-"))
        (folder / "answers").write_text("")
        os.chmod(folder / "answers", 0o600)
        cmd = as_root([shutil.which("bash") or "/bin/bash", str(self.source / "Linux" / "cloud" / "setup-linux.sh"),
                       "--answers", str(folder / "answers")])
        self.job.start(cmd, folder)

    # ---- buttons once it's set up

    def action(self, what: str) -> str:
        cloud = "/usr/local/bin/musiplex-cloud"
        if re.fullmatch(r"unpair-(\d{1,5}|\d{1,3}(\.\d{1,3}){3})", what):
            got = subprocess.run(as_root([cloud, "unpair", what[7:]]), capture_output=True, text=True, timeout=120)
            if got.returncode:
                raise ValueError((got.stderr or got.stdout).strip() or "The password wasn't given, so nothing was changed.")
            return got.stdout.strip()
        if re.fullmatch(r"firewall-(on|off|(open|close)-\d{1,5})", what):
            guard = "/usr/local/bin/musiplex-firewall"
            if not Path(guard).exists():
                raise ValueError("Update Musiplex on this server first (Updates › Download and Install).")
            got = subprocess.run(as_root([guard, *what.split("-")[1:]]), capture_output=True, text=True, timeout=120)
            if got.returncode:
                raise ValueError((got.stderr or got.stdout).strip() or "The password wasn't given, so nothing was changed.")
            return got.stdout.strip()
        units = ["musiplex-cloud"] + (["musiplex-caddy"] if read_json(INFO).get("role") == "main" and read_json(INFO).get("net") != "tailscale" else [])
        if what in ("restart", "stop", "start"):
            cmd = as_root(["systemctl", what, *units])
        elif what == "invite":
            cmd = as_root([cloud, "invite"])
        elif what == "pair":
            cmd = as_root([cloud, "pair"])
        elif what == "users":
            cmd = as_root([cloud, "users"])
        elif what in ("awake-on", "awake-off"):
            if not Path("/etc/systemd/system/musiplex-awake.service").exists() and what == "awake-on":
                return "Run the setup again from a Musiplex download to keep this laptop awake."
            cmd = as_root(["systemctl", "enable" if what == "awake-on" else "disable", "--now", "musiplex-awake"])
        elif what == "log":
            cmd = ["journalctl", "-u", "musiplex-cloud", "-n", "80", "--no-pager", "-o", "short"]
            got = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
            if got.stdout.strip() and "No journal files" not in got.stdout and "-- No entries --" not in got.stdout:
                return got.stdout
            cmd = as_root(cmd)
        else:
            raise ValueError("Unknown button.")
        got = subprocess.run(cmd, capture_output=True, text=True, timeout=120, stdin=subprocess.DEVNULL)
        if got.returncode in (126, 127) and cmd[0] == "pkexec":
            return "The password wasn't given, so nothing was changed."
        text = ANSI.sub("", (got.stdout + got.stderr).strip())
        if got.returncode:
            raise ValueError(text or "That didn't work.")
        return text or "Done."


def handler_for(app: App, port_holder: list[int]):
    page = (HERE / "server_app.html").read_text(encoding="utf-8")
    icon = (HERE / "musiplex-server.svg").read_bytes()

    class Handler(BaseHTTPRequestHandler):
        server_version = "MusiplexServer"

        def log_message(self, *a):          # quiet
            pass

        def guard(self) -> str | None:
            host = (self.headers.get("Host") or "").lower()
            if host not in (f"127.0.0.1:{port_holder[0]}", f"localhost:{port_holder[0]}"):
                self.send(403, b"no")
                return None
            prefix = f"/{app.token}/"
            if not self.path.startswith(prefix):
                self.send(404, b"not here")
                return None
            return self.path[len(prefix):].split("?", 1)[0]

        def send(self, status: int, body: bytes, kind="text/plain; charset=utf-8"):
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Frame-Options", "DENY")
            self.send_header("Referrer-Policy", "no-referrer")
            self.end_headers()
            self.wfile.write(body)

        def json(self, data, status=200):
            self.send(status, json.dumps(data).encode(), "application/json")

        def do_GET(self):
            path = self.guard()
            if path is None:
                return
            app.seen = time.time()
            if path == "":
                self.send(200, page.encode(), "text/html; charset=utf-8")
            elif path == "icon.svg":
                self.send(200, icon, "image/svg+xml")
            elif path == "api/state":
                self.json(app.state())
            elif path == "api/log":
                q = self.path.split("?", 1)[1] if "?" in self.path else ""
                start = int(m.group(1)) if (m := re.search(r"from=(\d+)", q)) else 0
                self.json({"lines": app.job.lines[start:], "next": len(app.job.lines),
                           "running": app.job.running, "code": app.job.code})
            else:
                self.send(404, b"not here")

        def do_POST(self):
            path = self.guard()
            if path is None:
                return
            if (self.headers.get("Content-Type") or "").split(";")[0] != "application/json":
                return self.send(415, b"json only")
            try:
                n = int(self.headers.get("Content-Length") or 0)
                body = json.loads(self.rfile.read(min(n, 65536)) or b"{}")
                if not isinstance(body, dict):
                    raise ValueError
            except ValueError:
                return self.json({"error": "That wasn't understood."}, 400)
            app.seen = time.time()
            try:
                if path == "api/hello":
                    return self.json({"ok": True})
                if path == "api/setup":
                    app.setup(body)
                    return self.json({"ok": True})
                if path == "api/update":
                    app.update()
                    return self.json({"ok": True})
                if path == "api/latest":
                    return self.json(app.latest())
                if path == "api/download":
                    install = body.get("install", True) is not False
                    return self.json({"version": app.download_newest(install=install), "restart": not install})
                if path == "api/action":
                    return self.json({"text": app.action(str(body.get("do", "")))})
                if path == "api/quit":
                    self.json({"ok": True})
                    app.seen = 0
                    return
            except (ValueError, RuntimeError) as e:
                return self.json({"error": str(e)}, 400)
            except subprocess.TimeoutExpired:
                return self.json({"error": "That took too long. Try again."}, 504)
            self.send(404, b"not here")

    return Handler


def open_window(url: str):
    for b in ("chromium", "chromium-browser", "google-chrome-stable", "google-chrome", "brave", "brave-browser",
              "microsoft-edge-stable", "vivaldi-stable", "vivaldi"):
        if shutil.which(b):
            subprocess.Popen([b, f"--app={url}", "--class=MusiplexServer", "--window-size=760,820"],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            return
    if shutil.which("xdg-open"):
        subprocess.Popen(["xdg-open", url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    else:
        webbrowser.open(url)


def main():
    ap = argparse.ArgumentParser(description="Musiplex Server")
    ap.add_argument("--source", help="a downloaded copy of Musiplex (has Linux/cloud/setup-linux.sh)")
    ap.add_argument("--no-window", action="store_true")
    ap.add_argument("--port", type=int, default=0)
    ap.add_argument("--token")
    ap.add_argument("--reopened", action="store_true", help=argparse.SUPPRESS)   # a window is already open
    ap.add_argument("--fresh", help=argparse.SUPPRESS)                             # remove this folder at the end
    args = ap.parse_args()
    source = Path(args.source).resolve() if args.source else HERE.parent.parent
    if source == DEST and not args.source:
        source = DEST                        # the installed copy: it can't update itself, but it can redo a setup
    app = App(source)
    if args.token:
        app.token = args.token
    if args.fresh:
        app.fresh = Path(args.fresh)
    port_holder = [0]
    server = ThreadingHTTPServer(("127.0.0.1", args.port), handler_for(app, port_holder))
    port_holder[0] = server.server_address[1]
    url = f"http://127.0.0.1:{port_holder[0]}/{app.token}/"
    threading.Thread(target=server.serve_forever, daemon=True).start()
    if args.no_window or args.reopened:
        print(url, flush=True)
    else:
        print("Musiplex Server is open in a window. (Closing this doesn't stop your server.)", flush=True)
        open_window(url)
    # Stays while the window is open (it says hello every few seconds) or the setup is running.
    while args.no_window or app.job.running or time.time() - app.seen < 45:
        time.sleep(1)
        if app.restart_into and not app.job.running:
            # A newer download for the setup: carry on in its app (same window, same address), so the
            # setup screen and its checks are the new ones too.
            new = app.restart_into
            server.shutdown()
            server.server_close()
            again = [sys.executable, str(new / "Linux" / "cloud" / "server_app.py"), "--source", str(new),
                     "--port", str(port_holder[0]), "--token", app.token, "--fresh", str(app.fresh)]
            os.execv(sys.executable, again + (["--no-window"] if args.no_window else ["--reopened"]))
    server.shutdown()
    if app.fresh:
        shutil.rmtree(app.fresh, ignore_errors=True)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(130)
