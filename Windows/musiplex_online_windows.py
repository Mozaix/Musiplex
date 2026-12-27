"""Musiplex Server for Windows (3.3.9): Musiplex Online on a Windows PC at home.

The same server as on a Linux computer at home (Linux/cloud/LINUX.md), with the same window
(Linux/cloud/server_app.html): it asks for your DuckDNS name and token and your account, then
runs by itself whenever you're signed in to Windows. Three parts, all in this one program:

  - Musiplex Online (Linux/cloud/musiplex_cloud.py), with a Musiplex server for each account
  - Caddy (caddy.exe, next to this program), for HTTPS with a free certificate
  - the DuckDNS updater: keeps yourname.duckdns.org pointing at your home every 5 minutes

    MusiplexServer.exe                 the window: set it up, or see that it's running
    MusiplexServer.exe --run           the server itself (started at sign-in; no window)
    MusiplexServer.exe --cloud ARGS    musiplex-cloud's commands (invite, users, adduser …)
    MusiplexServer.exe --backend ARGS  one account's server (started by Musiplex Online)
    MusiplexServer.exe --selftest      set up and start in a scratch folder, check it answers (CI)

Where things are kept: %LOCALAPPDATA%\\Musiplex Online (MUSIPLEX_ONLINE_HOME for tests).
"""

from __future__ import annotations

import argparse
import ctypes
import json
import os
import re
import secrets
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

FROZEN = getattr(sys, "frozen", False)
if FROZEN:
    BUNDLE = Path(getattr(sys, "_MEIPASS", Path(sys.executable).parent))
    sys.path[:0] = [str(BUNDLE)]
else:
    REPO = Path(__file__).resolve().parent.parent
    BUNDLE = REPO
    sys.path[:0] = [str(REPO / "Linux" / "cloud"), str(REPO / "Linux")]

WINDOWS = os.name == "nt"
HOME = Path(os.environ.get("MUSIPLEX_ONLINE_HOME") or
            Path(os.environ.get("LOCALAPPDATA") or Path.home() / "AppData" / "Local") / "Musiplex Online")
DATA = HOME / "data"              # accounts and everyone's songs
TLS = HOME / "caddy"              # Caddy's certificates
INFO = HOME / "server-info.json"  # what the setup chose (no secrets)
SECRET = HOME / "duckdns.json"    # the DuckDNS name and token
STATUS_DIR = HOME / "status"
LOG = HOME / "server.log"
PIDFILE = HOME / "run.pid"
GATEWAY_PORT = 8780
NO_WINDOW = 0x08000000 if WINDOWS else 0       # CREATE_NO_WINDOW
DETACHED = 0x00000008 if WINDOWS else 0        # DETACHED_PROCESS
RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"


def me() -> list[str]:
    """How to start this program again (the .exe, or python and this file)."""
    return [sys.executable] if FROZEN else [sys.executable, str(Path(__file__).resolve())]


def caddy_exe() -> str | None:
    for p in (Path(sys.executable).parent / "caddy.exe", BUNDLE / "caddy.exe", HOME / "caddy.exe"):
        if p.exists():
            return str(p)
    from shutil import which
    return which("caddy")


def read_json(path: Path) -> dict:
    try:
        got = json.loads(path.read_text(encoding="utf-8"))
        return got if isinstance(got, dict) else {}
    except (OSError, ValueError):
        return {}


def write_json(path: Path, data: dict):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=1), encoding="utf-8")
    os.replace(tmp, path)


def free(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        try:
            s.bind(("0.0.0.0", port))
            return True
        except OSError:
            return False


def pinged(port: int = GATEWAY_PORT) -> bool:
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/ping", timeout=2) as r:
            return r.read().strip() == b"musiplex"
    except OSError:
        return False


def listening(port: int) -> bool:
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=1):
            return True
    except OSError:
        return False


def duckdns(sub: str, token: str) -> bool:
    url = f"https://www.duckdns.org/update?domains={sub}&token={token}&ip="
    try:
        with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "MusiplexServer"}), timeout=15) as r:
            return r.read().strip() == b"OK"
    except OSError:
        return False


def laptop() -> bool:
    """A battery means a laptop (it may sleep with its lid closed)."""
    if not WINDOWS:
        return False

    class Power(ctypes.Structure):
        _fields_ = [("ac", ctypes.c_byte), ("flag", ctypes.c_byte), ("percent", ctypes.c_byte),
                    ("saver", ctypes.c_byte), ("life", ctypes.c_ulong), ("full", ctypes.c_ulong)]
    p = Power()
    return bool(ctypes.windll.kernel32.GetSystemPowerStatus(ctypes.byref(p))) and p.flag != -128 and (p.flag & 128) == 0


def start_at_sign_in(on: bool):
    """Starts the server when you sign in to Windows (no administrator needed)."""
    if not WINDOWS:
        return
    import winreg
    if on:      # (the list is made if this account doesn't have one yet)
        with winreg.CreateKeyEx(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, winreg.KEY_SET_VALUE) as k:
            winreg.SetValueEx(k, "Musiplex Online", 0, winreg.REG_SZ, subprocess.list2cmdline(me() + ["--run"]))
        return
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, winreg.KEY_SET_VALUE) as k:
            winreg.DeleteValue(k, "Musiplex Online")
    except OSError:     # no list, or not in it: nothing to turn off
        pass


def lid_stays_awake(on: bool):
    """Plugged in, closing the lid does nothing (instead of sleep) while the server is set to stay awake."""
    if WINDOWS:
        subprocess.run(["powercfg", "/setacvalueindex", "SCHEME_CURRENT", "SUB_BUTTONS", "LIDACTION", "0" if on else "1"],
                       capture_output=True, creationflags=NO_WINDOW)
        subprocess.run(["powercfg", "/setactive", "SCHEME_CURRENT"], capture_output=True, creationflags=NO_WINDOW)


def running_pid() -> int | None:
    try:
        pid = int(PIDFILE.read_text())
    except (OSError, ValueError):
        return None
    if WINDOWS:
        out = subprocess.run(["tasklist", "/FI", f"PID eq {pid}", "/NH"], capture_output=True, text=True, creationflags=NO_WINDOW).stdout
        return pid if str(pid) in out else None
    try:
        os.kill(pid, 0)
        return pid
    except OSError:
        return None


def start_server():
    if running_pid() or pinged():
        return
    subprocess.Popen(me() + ["--run"], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     creationflags=DETACHED | NO_WINDOW, close_fds=True)


def stop_server():
    pid = running_pid()
    if pid:
        if WINDOWS:
            subprocess.run(["taskkill", "/PID", str(pid), "/T", "/F"], capture_output=True, creationflags=NO_WINDOW)
        else:
            os.kill(pid, 15)
    for _ in range(20):
        if not pinged():
            break
        time.sleep(0.5)
    PIDFILE.unlink(missing_ok=True)


def cloud(*args: str, stdin: str | None = None) -> str:
    """musiplex-cloud's commands, with this server's data."""
    env = dict(os.environ, MUSIPLEX_CLOUD_DATA=str(DATA), XDG_DATA_HOME=str(TLS),
               MUSIPLEX_HTTPS_PORT=str(read_json(INFO).get("https_port") or 443))
    got = subprocess.run(me() + ["--cloud", "--data", str(DATA), *args], input=stdin, capture_output=True, text=True,
                         env=env, timeout=120, creationflags=NO_WINDOW)
    text = (got.stdout + got.stderr).strip()
    if got.returncode:
        raise ValueError(text or "That didn't work.")
    return text


def firewall_off() -> list[str]:
    """The kinds of network where Windows' own firewall is off. On, it blocks every port no one allowed."""
    if not WINDOWS:
        return []
    import winreg
    off = []
    for key, name in (("StandardProfile", "Private"), ("PublicProfile", "Public"), ("DomainProfile", "Work")):
        try:
            with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r"SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters"
                                                           r"\FirewallPolicy" + "\\" + key) as k:
                if winreg.QueryValueEx(k, "EnableFirewall")[0] == 0:
                    off.append(name)
        except OSError:
            pass
    return off


def caddyfile(domain: str, http_port: int, https_port: int, test: bool = False) -> str:
    return f"""{{
	http_port {http_port}
	https_port {https_port}
	admin off
	default_sni {domain}{chr(10) + chr(9) + "local_certs" + chr(10) + chr(9) + "skip_install_trust" if test else ""}
	servers {{
		protocols h1 h2
		timeouts {{
			read_header 15s
			idle 5m
		}}
	}}
}}

http://{domain} {{
	redir https://{domain}{{uri}} permanent
}}

{domain} {{
	header Strict-Transport-Security "max-age=31536000"
	reverse_proxy 127.0.0.1:{GATEWAY_PORT} {{
		flush_interval -1
	}}
}}
"""


# ---------------------------------------------------------------- the server itself (--run)

def run():
    HOME.mkdir(parents=True, exist_ok=True)
    if pinged():
        return                                          # already running
    PIDFILE.write_text(str(os.getpid()))
    log = open(LOG, "a", buffering=1, encoding="utf-8", errors="replace")
    sys.stdout = sys.stderr = log
    info = read_json(INFO)
    stop = threading.Event()

    # Awake: Windows doesn't sleep while this runs (the screen still turns off).
    def awake():
        while not stop.is_set():
            if WINDOWS:
                on = read_json(INFO).get("awake", True)
                ctypes.windll.kernel32.SetThreadExecutionState(0x80000000 | (0x00000001 if on else 0))
            stop.wait(60)
    threading.Thread(target=awake, daemon=True).start()

    # DuckDNS: your address follows your home's internet address.
    def keep_address():
        while not stop.is_set():
            d = read_json(SECRET)
            if d.get("sub") and d.get("token") and not info.get("test"):
                ok = duckdns(d["sub"], d["token"])
                print(time.strftime("%Y-%m-%d %H:%M:%S"), "DuckDNS", "updated" if ok else "didn't answer", flush=True)
            stop.wait(300)
    threading.Thread(target=keep_address, daemon=True).start()

    # Caddy: HTTPS, restarted if it stops.
    def keep_caddy():
        exe = caddy_exe()
        if not exe:
            print("caddy.exe is missing: reinstall Musiplex Server.", flush=True)
            return
        env = dict(os.environ, XDG_DATA_HOME=str(TLS), XDG_CONFIG_HOME=str(TLS))
        while not stop.is_set():
            p = subprocess.Popen([exe, "run", "--config", str(HOME / "Caddyfile"), "--adapter", "caddyfile"],
                                 stdout=log, stderr=log, stdin=subprocess.DEVNULL, env=env, creationflags=NO_WINDOW)
            while p.poll() is None and not stop.is_set():
                time.sleep(1)
            if p.poll() is None:
                p.terminate()
            stop.wait(3)
    threading.Thread(target=keep_caddy, daemon=True).start()

    os.environ.update(MUSIPLEX_CLOUD_DATA=str(DATA), XDG_DATA_HOME=str(TLS), MUSIPLEX_STATUS_DIR=str(STATUS_DIR),
                      MUSIPLEX_HTTPS_PORT=str(info.get("https_port") or 443))
    STATUS_DIR.mkdir(parents=True, exist_ok=True)
    import asyncio
    import musiplex_cloud
    try:
        asyncio.run(musiplex_cloud.Cloud(musiplex_cloud.Accounts(DATA), GATEWAY_PORT).run())
    finally:
        stop.set()
        PIDFILE.unlink(missing_ok=True)


# ---------------------------------------------------------------- the window

def make_app():
    import server_app

    class WinApp(server_app.App):
        """The Linux server app's window, with the setup done here instead of by setup-linux.sh."""

        def __init__(self):
            super().__init__(None)
            self.source = BUNDLE

        def state(self) -> dict:
            info = read_json(INFO)
            installed = bool(info.get("domain"))
            status = read_json(STATUS_DIR / "pair.json") if installed else {}
            on = installed and pinged()
            return {
                "platform": "windows",
                "installed": installed, "half": False,
                "running": on, "service": on or bool(running_pid()),
                "caddy": installed and listening(int(info.get("https_port") or 443)),
                "role": "main", "domain": info.get("domain"), "outside": None,
                "httpsPort": info.get("https_port"), "httpPort": info.get("http_port"),
                "lanAtSetup": info.get("lan"), "lan": server_app.lan_ip(), "wifi": None,
                "version": info.get("version"), "sourceVersion": None, "canUpdate": False, "canSetup": True,
                "laptop": laptop(), "awake": info.get("awake", True),
                "paired": status.get("paired"), "other": status.get("other"), "otherHome": status.get("otherHome"),
                "lastSync": status.get("lastSync"), "problem": status.get("problem"),
                "firewallOff": firewall_off(),
                "serving": status.get("serving", True), "statusAt": status.get("at") or (time.time() if on else None),
                "now": time.time(),
                "job": {"running": self.job.running, "code": self.job.code, "lines": len(self.job.lines)},
            }

        def setup(self, a: dict):
            if a.get("role") == "backup":
                raise ValueError("On Windows, Musiplex Server is your first server for now. Make an Android device or a "
                                 "Linux computer your backup.")
            sub = re.sub(r"\.duckdns\.org$", "", str(a.get("sub", "")).strip().lower())
            if not re.fullmatch(r"[a-z0-9-]+", sub):
                raise ValueError("Type the DuckDNS name you picked (letters, numbers and dashes).")
            token = str(a.get("token", "")).strip()
            if not re.fullmatch(r"[0-9a-f-]{36}", token):
                raise ValueError("That doesn't look like a DuckDNS token (36 letters, numbers and dashes, at the top of duckdns.org).")
            owner = str(a.get("owner", "")).strip().lower()
            if not server_app.NAME_RULE.match(owner):
                raise ValueError("Pick a name of 2–24 lowercase letters or numbers (dots, dashes and _ are fine too).")
            password = str(a.get("password", ""))
            if not 8 <= len(password) <= 200 or "\n" in password or "\r" in password:
                raise ValueError("Use at least 8 characters for the password, on one line.")
            email = str(a.get("email", "")).strip().lower()
            if email and not server_app.EMAIL_RULE.match(email):
                raise ValueError("That doesn't look like an email address.")
            awake = a.get("awake", True) is not False
            self.job.start_fn(lambda say: set_up(say, sub, token, owner, password, email, awake))

        def latest(self) -> dict:
            got = super().latest()
            got["mine"] = read_json(INFO).get("version") or VERSION
            got["newer"] = server_app.newer(got["version"], got["mine"])
            return got

        def download_newest(self, install: bool = True):
            """The newest Windows installer from GitHub, run (it updates this too; your data stays)."""
            req = urllib.request.Request(server_app.RELEASES, headers={"User-Agent": "MusiplexServer", "Accept": "application/vnd.github+json"})
            try:
                with urllib.request.urlopen(req, timeout=15) as r:
                    rel = json.loads(r.read())
                asset = next(x for x in rel.get("assets", [])
                             if re.fullmatch(r"Musiplex-[0-9.]+-Windows-Setup\.exe", str(x.get("name", ""))))
                url = asset["browser_download_url"]
                if not url.startswith(server_app.DOWNLOADS):
                    raise ValueError
                path = Path(tempfile.gettempdir()) / url.rsplit("/", 1)[1]
                with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "MusiplexServer"}), timeout=300) as r:
                    data = r.read()
                server_app.check_download(data, asset.get("digest"))
                path.write_bytes(data)
            except (OSError, ValueError, StopIteration, KeyError):
                raise ValueError("Couldn't download the newest Musiplex for Windows. Try again in a few minutes.")
            os.startfile(str(path))      # noqa: S606 — the installer, which asks before changing anything
            return str(rel.get("tag_name", "")).lstrip("v")

        def update(self, cleanup_extra=None):
            raise ValueError("Use Download and Install to update.")

        def action(self, what: str) -> str:
            if what == "start":
                start_server()
                return "Started."
            if what == "stop":
                stop_server()
                return "Stopped."
            if what == "restart":
                stop_server()
                start_server()
                return "Restarted."
            if what in ("invite", "users"):
                return cloud(what)
            if what == "pair":
                raise ValueError("Backups for a Windows server come in a later version.")
            if what in ("awake-on", "awake-off"):
                info = read_json(INFO)
                info["awake"] = what == "awake-on"
                write_json(INFO, info)
                lid_stays_awake(info["awake"])
                return "Done."
            if what == "log":
                try:
                    return "\n".join(LOG.read_text(encoding="utf-8", errors="replace").splitlines()[-80:]) or "Nothing yet."
                except OSError:
                    return "Nothing yet."
            raise ValueError("Unknown button.")

    return server_app, WinApp


def set_up(say, sub: str, token: str, owner: str, password: str, email: str, awake: bool, test: bool = False):
    """The whole setup, step by step (each '==> ' line shows in the window)."""
    domain = f"{sub}.duckdns.org"
    say("==> Checking your DuckDNS name")
    if not test and not duckdns(sub, token):
        raise ValueError("DuckDNS didn't accept that name and token. Check both on duckdns.org and try again.")
    HOME.mkdir(parents=True, exist_ok=True)
    write_json(SECRET, {"sub": sub, "token": token})
    if WINDOWS:   # only you can read it
        subprocess.run(["icacls", str(SECRET), "/inheritance:r", "/grant:r", f"{os.environ.get('USERNAME', '')}:F"],
                       capture_output=True, creationflags=NO_WINDOW)
    say(f"Your address: https://{domain}")

    say("==> Picking the ports")
    stop_server()
    info = read_json(INFO)
    http_port = info.get("http_port") or (80 if free(80) else 8080 if free(8080) else 0)
    https_port = info.get("https_port") or (443 if free(443) else 8443 if free(8443) else 0)
    if not https_port:
        raise ValueError("Ports 443 and 8443 are both taken by another program on this PC. Close it and try again.")
    say(f"HTTPS on port {https_port}" + (f", HTTP on port {http_port}" if http_port else ""))
    (HOME / "Caddyfile").write_text(caddyfile(domain, http_port or 8080, https_port, test), encoding="utf-8")

    say("==> Your account")
    DATA.mkdir(parents=True, exist_ok=True)
    users = cloud("users")
    if re.search(rf"^{re.escape(owner)}\s", users, re.M):
        say(f"{owner} is already here: kept as it is.")
    else:
        cloud("adduser", owner, "--password-stdin", "--email", email, stdin=password + "\n")
        say(f"Made {owner}, the owner.")
    cloud("address", f"https://{domain}")

    lan = None
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("192.0.2.1", 9))
            lan = s.getsockname()[0]
    except OSError:
        pass
    write_json(INFO, {"role": "main", "domain": domain, "http_port": http_port, "https_port": https_port,
                      "lan": lan, "version": VERSION, "awake": awake, "test": test})

    say("==> Starting it, now and whenever you sign in to Windows")
    start_at_sign_in(not test)
    if awake and laptop():
        lid_stays_awake(True)
    start_server()
    for _ in range(60):
        if pinged():
            break
        time.sleep(1)
    else:
        raise ValueError(f"It didn't start. The log is in {LOG}.")
    say("Running.")
    say("")
    say("==> Last step: your router")
    say("Open your router's page (often 192.168.1.1 or 192.168.0.1; the password is usually on its sticker).")
    say(f"1. Give this PC a fixed address: DHCP reservation for {lan or 'this PC'}.")
    say(f"2. Port forwarding to {lan or 'this PC'}: TCP 443 → {https_port}" + (f" and TCP 80 → {http_port}" if http_port else "") + ".")
    say(f"Then open https://{domain} from your phone on mobile data. The first time can take a minute (the certificate).")
    say("If Windows asks whether to allow Musiplex or Caddy through the firewall, choose Allow (Private and Public).")


def selftest() -> int:
    """CI: the setup and the server in a scratch folder, with a made-up address and Caddy's own test certificate."""
    log = HOME / "selftest.log"
    HOME.mkdir(parents=True, exist_ok=True)

    def show(*a):                                           # no console in the .exe: kept in a file too
        print(*a, flush=True)
        with open(log, "a", encoding="utf-8") as f:
            f.write(" ".join(str(x) for x in a) + "\n")
    try:
        show("selftest: starting in", HOME)
        set_up(show, "ci-test", "00000000-0000-0000-0000-000000000000", "owner1", "test-pass-111", "", False, test=True)
        req = urllib.request.Request(f"http://127.0.0.1:{GATEWAY_PORT}/account/login", method="POST",
                                     data=json.dumps({"user": "owner1", "password": "test-pass-111", "device": "ci"}).encode(),
                                     headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=20) as r:
            ok = b"token" in r.read()
        https = listening(int(read_json(INFO)["https_port"]))
        show("sign-in:", ok, "· HTTPS port answers:", https)
        return 0 if ok and https else 1
    except Exception as e:                                  # noqa: BLE001
        show("selftest failed:", repr(e))
        import traceback
        show(traceback.format_exc())
        try:
            show(LOG.read_text(errors="replace")[-3000:])
        except OSError:
            pass
        return 1
    finally:
        stop_server()


VERSION = "?"


def main():
    global VERSION
    for stream in (sys.stdout, sys.stderr):    # a Windows console may not take "→" (none in the .exe)
        if stream is not None and hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8", errors="replace")
    import musiplex_server
    VERSION = musiplex_server.VERSION
    if len(sys.argv) > 1 and sys.argv[1] == "--backend":
        sys.argv = [sys.argv[0]] + sys.argv[2:]
        return musiplex_server.main()
    if len(sys.argv) > 1 and sys.argv[1] == "--cloud":
        sys.argv = [sys.argv[0]] + sys.argv[2:]
        import musiplex_cloud
        return musiplex_cloud.main()
    ap = argparse.ArgumentParser(description="Musiplex Server for Windows")
    ap.add_argument("--run", action="store_true")
    ap.add_argument("--selftest", action="store_true")
    ap.add_argument("--uninstall", action="store_true")
    ap.add_argument("--no-window", action="store_true")
    ap.add_argument("--port", type=int, default=0)
    args = ap.parse_args()
    if args.run:
        return run()
    if args.selftest:
        sys.exit(selftest())
    if args.uninstall:                  # the uninstaller: stop it and its start at sign-in (your data stays)
        stop_server()
        start_at_sign_in(False)
        if read_json(INFO).get("awake") and laptop():
            lid_stays_awake(False)
        return
    server_app, WinApp = make_app()
    app = WinApp()
    port_holder = [0]
    from http.server import ThreadingHTTPServer
    server = ThreadingHTTPServer(("127.0.0.1", args.port), server_app.handler_for(app, port_holder))
    port_holder[0] = server.server_address[1]
    url = f"http://127.0.0.1:{port_holder[0]}/{app.token}/"
    threading.Thread(target=server.serve_forever, daemon=True).start()
    if args.no_window:
        print(url, flush=True)
    else:
        open_window(url)
    while args.no_window or app.job.running or time.time() - app.seen < 45:
        time.sleep(1)
    server.shutdown()


def open_window(url: str):
    """Edge's app mode (every Windows has Edge), else the default browser."""
    for edge in (Path(os.environ.get("ProgramFiles(x86)", "")) / "Microsoft/Edge/Application/msedge.exe",
                 Path(os.environ.get("ProgramFiles", "")) / "Microsoft/Edge/Application/msedge.exe"):
        if edge.exists():
            subprocess.Popen([str(edge), f"--app={url}", "--window-size=760,860"], creationflags=DETACHED)
            return
    import webbrowser
    webbrowser.open(url)


if __name__ == "__main__":
    main()
