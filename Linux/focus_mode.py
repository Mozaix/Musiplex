"""Focus mode on Windows and Linux: the same Focus the Mac and the phones have.

- The websites, the on/off switch and who switched it on are shared with every device
  (the rules are the Mac's, Shared/FocusModel.swift): only the device that turned Focus on
  can turn it off or take things off the lists while it's on.
- The apps to keep closed are this computer's own list (a Windows app means nothing to a
  Mac), closed from here: no extra permission needed.
- Websites and IP addresses need a small blocker installed once with your permission
  (focus_blocker.py on Linux, focus_blocker.ps1 on Windows). It reads focus-block.txt,
  which this file writes, and only runs while Focus is on.
"""

from __future__ import annotations

import asyncio
import ipaddress
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import time
from pathlib import Path

WINDOWS = os.name == "nt"
BLOCKER_VERSION = "1"          # must match "version 1" in focus_blocker.py / focus_blocker.ps1
MAX_ITEMS = 500
NO_WINDOW = 0x08000000

EMPTY = {"on": False, "owner": "", "ownerName": "", "since": 0.0, "changed": 0.0,
         "domains": [], "macApps": [], "listsChanged": 0.0}


# ----------------------------------------------------------------------------- the shared state

def is_ip(s: str) -> bool:
    try:
        ipaddress.ip_network(s, strict=False)
        return True
    except ValueError:
        return False


def clean_domain(raw) -> str | None:
    """"https://www.YouTube.com/watch?v=1" → "youtube.com"; IP addresses stay as they are.
    None for anything that isn't a website or an address."""
    s = str(raw or "").strip().lower()
    if "://" in s:
        s = s.split("://", 1)[1]
    if is_ip(s):
        return s
    s = re.split(r"[/?#]", s, maxsplit=1)[0]
    s = s.rsplit("@", 1)[-1]
    if is_ip(s):
        return s
    s = s.split(":", 1)[0].removeprefix("www.").rstrip(".")
    if len(s) <= 253 and re.fullmatch(r"[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)+", s):
        return s
    return None


def clean_state(raw) -> dict | None:
    """A copy from another device, with every field present and of the right kind (the Mac
    and the iPhone app refuse a state with a missing field)."""
    if not isinstance(raw, dict):
        return None
    def number(k):
        v = raw.get(k)
        return float(v) if isinstance(v, (int, float)) and not isinstance(v, bool) and abs(v) < 1e12 else 0.0
    domains = []
    for d in raw.get("domains") or []:
        c = clean_domain(d)
        if c and c not in domains:
            domains.append(c)
    apps = []
    for a in raw.get("macApps") or []:
        if isinstance(a, dict):
            apps.append({k: str(a.get(k) or "")[:500] for k in ("name", "bundleID", "path")})
    return {"on": raw.get("on") is True, "owner": str(raw.get("owner") or "")[:200],
            "ownerName": str(raw.get("ownerName") or "")[:100], "since": number("since"),
            "changed": number("changed"), "domains": domains[:MAX_ITEMS], "macApps": apps[:MAX_ITEMS],
            "listsChanged": number("listsChanged")}


def app_key(a: dict) -> str:
    return a.get("bundleID") or a.get("path") or ""


def merged(mine: dict, other: dict, sender: str, trust_off=False) -> dict:
    """The Mac's rules: the newest change wins, except that only the device that turned Focus
    on can turn it off, or take things off the lists while it's on."""
    out = dict(mine)
    if other["changed"] > mine["changed"]:
        if other["on"]:
            if not mine["on"]:
                out.update(on=True, owner=other["owner"], ownerName=other["ownerName"], since=other["since"])
            out["changed"] = other["changed"]
        elif not mine["on"] or trust_off or sender == mine["owner"]:
            out.update(on=False, changed=other["changed"])
    if other["listsChanged"] > mine["listsChanged"]:
        if out["on"] and not trust_off and sender != out["owner"]:
            have = {app_key(a) for a in mine["macApps"]}
            out["domains"] = mine["domains"] + [d for d in other["domains"] if d not in mine["domains"]]
            out["macApps"] = mine["macApps"] + [a for a in other["macApps"] if app_key(a) not in have]
        else:
            out["domains"], out["macApps"] = other["domains"], other["macApps"]
        out["listsChanged"] = other["listsChanged"]
    return out


# ----------------------------------------------------------------------------- apps on Linux

INTERPRETERS = re.compile(r"^(python[\d.]*|node|electron\d*|java|bash|sh|dash|zsh|perl|ruby|mono|env|gjs|gjs-console)$")
APP_DIRS = ("/opt/", "/usr/lib/", "/usr/lib64/", "/usr/share/", "/usr/local/lib/", "/snap/")
# Never closed, whatever is on the list.
LINUX_KEEP = {"systemd", "dbus-daemon", "dbus-broker", "plasmashell", "kwin_wayland", "kwin_x11", "gnome-shell",
              "xorg", "xwayland", "pipewire", "wireplumber", "sddm", "gdm", "login", "polkitd", "ksmserver",
              "startplasma-wayland", "startplasma-x11", "gnome-session-binary", "hyprland", "sway"}


def desktop_dirs() -> list[Path]:
    data = [Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share")]
    data += [Path(p) for p in (os.environ.get("XDG_DATA_DIRS") or "/usr/local/share:/usr/share").split(":") if p]
    data += [Path("/usr/local/share"), Path("/usr/share"), Path("/var/lib/flatpak/exports/share"),
             Path.home() / ".local/share/flatpak/exports/share", Path("/var/lib/snapd/desktop")]
    out = []
    for d in data:
        d = d / "applications"
        if d not in out:
            out.append(d)
    return out


def read_desktop(path: Path) -> dict | None:
    """Name, command and window class from an app menu entry; None if it isn't a visible app."""
    try:
        lines = path.read_text(errors="replace").splitlines()
    except OSError:
        return None
    entry, inside = {}, False
    for line in lines:
        line = line.strip()
        if line.startswith("["):
            inside = line == "[Desktop Entry]"
        elif inside and "=" in line and not line.startswith("#"):
            k, v = line.split("=", 1)
            entry.setdefault(k.strip(), v.strip())
    if entry.get("Type", "Application") != "Application" or not entry.get("Exec") or not entry.get("Name"):
        return None
    if "true" in (entry.get("NoDisplay", "").lower(), entry.get("Hidden", "").lower()):
        return None
    return {"id": path.stem, "name": entry["Name"][:100], "exec": entry["Exec"][:500],
            "wm": entry.get("StartupWMClass", "")[:100]}


def linux_apps() -> list[dict]:
    seen = {}
    for folder in desktop_dirs():
        if not folder.is_dir():
            continue
        for f in sorted(folder.rglob("*.desktop")):
            if f.stem in seen or f.stem in ("musiplex", "workload"):
                continue
            app = read_desktop(f)
            if app:
                seen[f.stem] = app
    return sorted(seen.values(), key=lambda a: a["name"].lower())


def linux_rule(app: dict) -> dict:
    """How to recognise an app's processes, from its menu entry."""
    rule = {"id": app.get("id", ""), "flatpak": "", "args": [], "real": "", "home": "", "names": set()}
    try:
        words = shlex.split(app.get("exec", ""))
    except ValueError:
        words = app.get("exec", "").split()
    if words and os.path.basename(words[0]) == "env":
        words = words[1:]
    while words and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", words[0]):
        words = words[1:]
    if not words:
        return rule
    base = os.path.basename(words[0]).lower()
    if base == "flatpak":
        # Options can come before the app's ID: flatpak run --branch=stable --command=x com.app.Name
        ids = [w for w in words[1:] if not w.startswith("-") and w.count(".") >= 2]
        rule["flatpak"] = ids[0] if ids else app.get("id", "")
        return rule
    web = [w for w in words[1:] if w.startswith(("--app-id=", "--app="))]
    if web:                          # a website installed as an app: not the whole browser
        rule["args"] = web
        return rule
    if not INTERPRETERS.match(base):
        rule["names"].add(base)
        found = shutil.which(words[0]) or words[0]
        rule["real"] = os.path.realpath(found)
        folder = os.path.dirname(rule["real"])
        if any(folder.startswith(d) and len(folder) > len(d) for d in APP_DIRS):
            rule["home"] = folder + "/"
        if app.get("wm"):
            rule["names"].add(app["wm"].lower())
    elif len(words) > 1 and os.path.isabs(words[1]):
        rule["real"] = os.path.realpath(words[1])
    return rule


def _unit(app_id: str) -> str:
    """An app's ID as systemd writes it in a unit name."""
    return "".join(c if c.isalnum() or c in "_." else f"\\x{ord(c):02x}" for c in app_id)


def linux_match(p: dict, rule: dict) -> bool:
    """p: {"exe", "argv", "cgroup"} of a running process."""
    if rule["flatpak"]:
        return f"/app-flatpak-{_unit(rule['flatpak'])}-" in p["cgroup"] or f"/app-flatpak-{rule['flatpak']}-" in p["cgroup"]
    # KDE and GNOME put every app opened from the menu in a unit named after its menu entry.
    if rule["id"] and re.search(r"/app-(?:[a-z]+-)?(?:%s|%s)(?:@|-\d+|\.s)" % (re.escape(rule["id"]), re.escape(_unit(rule["id"]))), p["cgroup"]):
        return True
    if rule["args"]:
        return any(a in p["argv"] for a in rule["args"])

    def same(path: str) -> bool:
        if not path:
            return False
        if path == rule["real"] or (rule["home"] and path.startswith(rule["home"])):
            return True
        if os.path.basename(path).lower() in rule["names"]:
            return True
        for d in APP_DIRS:
            if path.startswith(d):
                return path[len(d):].split("/", 1)[0].lower() in rule["names"]
        return False

    exe = p["exe"].removesuffix(" (deleted)")
    if same(exe):
        return True
    if INTERPRETERS.match(os.path.basename(exe).lower()):
        script = next((a for a in p["argv"][1:3] if not a.startswith("-")), "")
        return script.startswith("/") and same(os.path.realpath(script))
    return False


def linux_processes() -> dict[int, dict]:
    out, uid = {}, os.getuid()
    for name in os.listdir("/proc"):
        if not name.isdigit():
            continue
        base = f"/proc/{name}"
        try:
            if os.stat(base).st_uid != uid:
                continue
            with open(base + "/cmdline", "rb") as f:
                argv = [a.decode(errors="replace") for a in f.read().split(b"\0") if a]
            with open(base + "/cgroup") as f:
                cgroup = f.read()
            with open(base + "/stat") as f:
                ppid = int(f.read().rsplit(")", 1)[1].split()[1])
            out[int(name)] = {"exe": os.readlink(base + "/exe"), "argv": argv, "cgroup": cgroup, "ppid": ppid}
        except (OSError, ValueError, IndexError):
            continue
    return out


def linux_victims(procs: dict[int, dict], rules: list[dict], me: int) -> list[int]:
    """Which processes to close. Never the desktop itself, this server, or Musiplex's own window
    (a browser window opened with --app=http://127.0.0.1:…/app) and what that window started."""
    keep = set()
    up = me
    while up in procs and up not in keep:
        keep.add(up)
        up = procs[up]["ppid"]
    ours = {pid for pid, p in procs.items()
            if "/app-musiplex" in p["cgroup"] or "/musiplex.service" in p["cgroup"]
            or any(re.match(r"--app=http://(127\.0\.0\.1|localhost):\d+/(app|workload)", a) for a in p["argv"])}

    def mine(pid):
        hops = 0
        while pid in procs and hops < 40:
            if pid in ours:
                return True
            pid, hops = procs[pid]["ppid"], hops + 1
        return False

    return [pid for pid, p in procs.items()
            if pid not in keep and os.path.basename(p["exe"]).lower() not in LINUX_KEEP
            and any(linux_match(p, r) for r in rules) and not mine(pid)]


# ----------------------------------------------------------------------------- apps on Windows

# Never closed: Windows itself, and Musiplex.
WINDOWS_KEEP = {"explorer.exe", "csrss.exe", "winlogon.exe", "wininit.exe", "services.exe", "lsass.exe", "smss.exe",
                "svchost.exe", "dwm.exe", "system", "registry", "fontdrvhost.exe", "sihost.exe", "ctfmon.exe",
                "taskhostw.exe", "conhost.exe", "runtimebroker.exe", "searchhost.exe", "startmenuexperiencehost.exe",
                "shellexperiencehost.exe", "applicationframehost.exe", "taskmgr.exe", "logonui.exe", "lockapp.exe",
                "textinputhost.exe", "msedgewebview2.exe", "systemsettings.exe", "consent.exe",
                "musiplex.exe", "workload.exe"}


def clean_exe(name) -> str | None:
    n = re.split(r"[\\/]", str(name or "").strip())[-1].lower()
    if not re.fullmatch(r'[^\\/:*?"<>|\x00-\x1f]{1,120}\.exe', n) or n in WINDOWS_KEEP:
        return None
    return n


def _windows_processes():
    """[(pid, "name.exe")] (Win32 snapshot: cheap enough to look every two seconds)."""
    import ctypes
    from ctypes import wintypes

    class Entry(ctypes.Structure):
        _fields_ = [("dwSize", wintypes.DWORD), ("cntUsage", wintypes.DWORD), ("pid", wintypes.DWORD),
                    ("heap", ctypes.c_size_t), ("module", wintypes.DWORD), ("threads", wintypes.DWORD),
                    ("parent", wintypes.DWORD), ("pri", wintypes.LONG), ("flags", wintypes.DWORD),
                    ("exe", wintypes.WCHAR * 260)]
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.CreateToolhelp32Snapshot.restype = wintypes.HANDLE
    k.CreateToolhelp32Snapshot.argtypes = [wintypes.DWORD, wintypes.DWORD]
    k.Process32FirstW.argtypes = k.Process32NextW.argtypes = [wintypes.HANDLE, ctypes.POINTER(Entry)]
    k.CloseHandle.argtypes = [wintypes.HANDLE]
    snap = k.CreateToolhelp32Snapshot(2, 0)
    if not snap or snap == ctypes.c_void_p(-1).value:
        return []
    out, e = [], Entry()
    e.dwSize = ctypes.sizeof(Entry)
    try:
        more = k.Process32FirstW(snap, ctypes.byref(e))
        while more:
            out.append((e.pid, e.exe))
            more = k.Process32NextW(snap, ctypes.byref(e))
    finally:
        k.CloseHandle(snap)
    return out


def _windows_kill(pid: int):
    import ctypes
    from ctypes import wintypes
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.OpenProcess.restype = wintypes.HANDLE
    k.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    k.TerminateProcess.argtypes = [wintypes.HANDLE, wintypes.UINT]
    k.CloseHandle.argtypes = [wintypes.HANDLE]
    h = k.OpenProcess(0x0001, False, pid)        # PROCESS_TERMINATE
    if h:
        k.TerminateProcess(h, 1)
        k.CloseHandle(h)


def _windows_open() -> list[dict]:
    """Apps with a window open right now."""
    import ctypes
    from ctypes import wintypes
    u = ctypes.WinDLL("user32", use_last_error=True)
    names = dict(_windows_processes())
    found: dict[str, dict] = {}
    proto = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)

    def each(hwnd, _):
        if u.IsWindowVisible(hwnd) and u.GetWindowTextLengthW(hwnd) > 0:
            pid = wintypes.DWORD()
            u.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
            exe = clean_exe(names.get(pid.value, ""))
            if exe and exe not in found:
                found[exe] = {"id": exe, "name": names[pid.value][:-4], "open": True}
        return True
    u.EnumWindows(proto(each), 0)
    return list(found.values())


START_MENU = r"""
$ErrorActionPreference='SilentlyContinue'; [Console]::OutputEncoding=[Text.Encoding]::UTF8
$sh = New-Object -ComObject WScript.Shell
$dirs = [Environment]::GetFolderPath('CommonPrograms'), [Environment]::GetFolderPath('Programs')
@(Get-ChildItem $dirs -Recurse -Filter *.lnk | ForEach-Object {
  $l = $sh.CreateShortcut($_.FullName); @{ n = $_.BaseName; t = $l.TargetPath; a = $l.Arguments }
}) | ConvertTo-Json -Compress
"""


def windows_apps() -> list[dict]:
    """Open apps first, then everything in the Start menu."""
    apps = {a["id"]: a for a in _windows_open()}
    root = os.environ.get("SystemRoot", r"C:\Windows").lower()
    try:
        r = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command", START_MENU],
                           capture_output=True, timeout=20, creationflags=NO_WINDOW)
        links = json.loads(r.stdout.decode("utf-8", "replace") or "[]")
    except Exception:
        links = []
    for l in links if isinstance(links, list) else [links]:
        target, args, name = str(l.get("t") or ""), str(l.get("a") or ""), str(l.get("n") or "")
        # Discord, Slack and others start through an updater: "Update.exe --processStart Discord.exe".
        starts = re.search(r'--processStart[= ]"?([^"\s]+\.exe)', args, re.I)
        exe = clean_exe(starts.group(1) if starts else target)
        if not exe or target.lower().startswith(root) or re.search(r"unins|uninstall", exe + name, re.I):
            continue
        if exe in apps:
            apps[exe]["name"] = name or apps[exe]["name"]
        else:
            apps[exe] = {"id": exe, "name": name[:100], "open": False}
    return sorted(apps.values(), key=lambda a: (not a["open"], a["name"].lower()))


# ----------------------------------------------------------------------------- this computer

class Focus:
    """This computer's copy of Focus, and what it does about it."""

    def __init__(self, folder: Path, owner: str, name: str, on_change):
        self.folder, self.owner, self.name, self.on_change = folder, owner, name, on_change
        self.file = folder / "focus.json"
        self.apps_file = folder / "focus-apps.json"
        self.block_file = folder / "focus-block.txt"
        self.state = clean_state(self._load(self.file)) or dict(EMPTY)
        apps = self._load(self.apps_file)
        self.apps: list[dict] = [a for a in apps if isinstance(a, dict) and a.get("id")] if isinstance(apps, list) else []
        self.installing = False
        self.error = ""
        self.rules: list[dict] | None = None
        self.wake = asyncio.Event()
        self._write_block()

    @staticmethod
    def _load(path: Path):
        try:
            return json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return None

    @staticmethod
    def _save(path: Path, text: str):
        tmp = path.with_suffix(".tmp")
        tmp.write_text(text, encoding="utf-8", newline="\n")
        for _ in range(10):
            try:
                tmp.replace(path)
                return
            except PermissionError:      # Windows: the blocker is reading it this instant
                time.sleep(0.05)
        path.write_text(text, encoding="utf-8", newline="\n")

    # ---- what may be changed here

    @property
    def can_turn_off(self) -> bool:
        return self.state["on"] and self.state["owner"] == self.owner

    @property
    def can_remove(self) -> bool:
        return not self.state["on"] or self.can_turn_off

    def change(self, action: str, value) -> str | None:
        """A change made in this computer's Musiplex window. Returns what went wrong, if anything."""
        s, t = self.state, time.time()
        if action == "on":
            if not s["on"]:
                s.update(on=True, owner=self.owner, ownerName=self.name, since=t, changed=t)
        elif action == "off":
            if s["on"] and not self.can_turn_off:
                return f"Only {s['ownerName'] or 'the device that turned it on'} can turn it off."
            if s["on"]:
                s.update(on=False, changed=t)
        elif action == "addDomain":
            d = clean_domain(value)
            if not d:
                return "That isn't a website or an IP address."
            if d in s["domains"]:
                return None
            if len(s["domains"]) >= MAX_ITEMS:
                return "The list is full."
            s["domains"] = s["domains"] + [d]
            s["listsChanged"] = t
        elif action in ("removeDomain", "removeMacApp", "removeApp") and not self.can_remove:
            return f"Only {s['ownerName'] or 'the device that turned Focus on'} can take things off while Focus is on."
        elif action == "removeDomain":
            s["domains"] = [d for d in s["domains"] if d != value]
            s["listsChanged"] = t
        elif action == "removeMacApp":
            s["macApps"] = [a for a in s["macApps"] if app_key(a) != value]
            s["listsChanged"] = t
        elif action == "addApp":
            return self._add_app(value)
        elif action == "removeApp":
            self.apps = [a for a in self.apps if a["id"] != value]
            self._apps_changed()
            return None
        else:
            return "Unknown change."
        self._changed()
        return None

    def _add_app(self, value) -> str | None:
        value = value if isinstance(value, dict) else {}
        if WINDOWS:
            exe = clean_exe(value.get("id"))
            if not exe:
                return "That app can't be blocked."
            app = {"id": exe, "name": str(value.get("name") or exe[:-4])[:100]}
        else:
            app = next((a for a in linux_apps() if a["id"] == value.get("id")), None)
            if not app:
                return "That app isn't installed here."
        if not any(a["id"] == app["id"] for a in self.apps):
            self.apps.append(app)
            self._apps_changed()
        return None

    def _apps_changed(self):
        self._save(self.apps_file, json.dumps(self.apps))
        self.rules = None
        self._write_block()
        self.wake.set()

    def _changed(self):
        self._save(self.file, json.dumps(self.state))
        self._write_block()
        self.wake.set()
        self.on_change()

    # ---- from other devices

    def receive(self, raw, sender: str, trusted=False) -> bool:
        """Another device's copy arrived. True when the sender should be told what we have now
        (it's out of date, or asked for something it may not do). `trusted`: the linked Mac,
        or another server, which has already checked who may turn Focus off."""
        other = clean_state(raw)
        if other is None:
            return False
        new = merged(self.state, other, sender, trust_off=trusted)
        if other["changed"] > self.state["changed"] and not other["on"] and new["on"]:
            new["changed"] = time.time()             # refused: newer than the request, so it's heard
        if new["listsChanged"] == other["listsChanged"] and (new["domains"], new["macApps"]) != (other["domains"], other["macApps"]):
            new["listsChanged"] = time.time()        # both lists were put together: newer than either
        if new != self.state:
            self.state = new
            self._changed()
            return False                             # on_change tells everyone
        return new != other

    def json(self) -> str:
        return json.dumps(self.state)

    # ---- the blocker for websites

    def _write_block(self):
        lines = ["on" if self.state["on"] else "off"]
        lines += [("ip " if is_ip(d) else "domain ") + d for d in self.state["domains"]]
        if WINDOWS:
            lines += ["app " + a["id"] for a in self.apps]
        try:
            self._save(self.block_file, "\n".join(lines) + "\n")
        except OSError as e:
            print("focus: couldn't write the block list:", e, flush=True)

    @staticmethod
    def blocker_home() -> Path:
        if WINDOWS:
            return Path(os.environ.get("ProgramW6432") or os.environ.get("ProgramFiles") or r"C:\Program Files") / "Musiplex Focus" / "focus_blocker.ps1"
        return Path("/usr/local/lib/musiplex/focus_blocker.py")

    def blocker(self) -> str:
        """"on" (installed), "old" (needs updating) or "off"."""
        try:
            text = self.blocker_home().read_text(encoding="utf-8", errors="replace")
        except OSError:
            return "off"
        return "on" if re.search(rf"^# version {BLOCKER_VERSION}$", text, re.M) else "old"

    @staticmethod
    def blocker_source() -> Path | None:
        here = Path(__file__).resolve().parent
        name = "focus_blocker.ps1" if WINDOWS else "focus_blocker.py"
        for p in (Path(getattr(sys, "_MEIPASS", here)) / name, here / name, here.parent / "Windows" / name):
            if p.is_file():
                return p
        return None

    def command(self) -> str:
        """Linux: the same thing to paste in a terminal, if no password window can be shown."""
        src = self.blocker_source()
        if WINDOWS or not src:
            return ""
        return f"sudo /usr/bin/python3 -I {shlex.quote(str(src))} --install {shlex.quote(str(self.block_file))}"

    async def install(self, remove=False):
        if self.installing:
            return
        if remove and self.state["on"]:
            self.error = "Turn Focus off first."
            return
        self.installing, self.error = True, ""
        try:
            self.error = await asyncio.get_running_loop().run_in_executor(None, self._elevated, remove)
        finally:
            self.installing = False
        await asyncio.get_running_loop().run_in_executor(None, self.kick)

    def _elevated(self, remove: bool) -> str:
        src = self.blocker_source()
        if src is None:
            return "The blocker is missing from this copy of Musiplex."
        if WINDOWS:
            args = f'-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{src}" '
            args += "-Remove" if remove else f'-Install -StateFile "{self.block_file}"'
            return _run_as_admin(args)
        if not shutil.which("pkexec"):
            return "No password window on this computer: use the command below instead."
        cmd = ["pkexec", "/usr/bin/python3", "-I", str(src)]
        cmd += ["--remove"] if remove else ["--install", str(self.block_file)]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode == 0:
            return ""
        if r.returncode == 126:
            return "Cancelled."
        if r.returncode == 127:
            return "The password window couldn't open: use the command below instead."
        return (r.stderr.strip().splitlines() or ["It didn't install."])[-1][:300]

    def kick(self):
        """Windows: start the blocker (it stops by itself once Focus is off). On Linux systemd
        starts it when the list changes."""
        if WINDOWS and self.state["on"] and self.blocker() != "off":
            try:
                subprocess.run(["schtasks", "/run", "/tn", "Musiplex Focus"], capture_output=True,
                               creationflags=NO_WINDOW, timeout=10)
            except (OSError, subprocess.SubprocessError):
                pass

    # ---- keeping apps closed

    def close_apps(self) -> int:
        if not self.state["on"] or not self.apps:
            return 0
        if WINDOWS:
            names = {a["id"] for a in self.apps} - WINDOWS_KEEP
            pids = [pid for pid, name in _windows_processes() if name.lower() in names and pid != os.getpid()]
            for pid in pids:
                _windows_kill(pid)
            return len(pids)
        if not os.path.isdir("/proc"):
            return 0
        if self.rules is None:
            self.rules = [linux_rule(a) for a in self.apps]
        pids = linux_victims(linux_processes(), self.rules, os.getpid())
        for pid in pids:
            try:
                os.kill(pid, 9)
            except OSError:
                pass
        return len(pids)

    async def loop(self):
        """Every 2 seconds while Focus is on; asleep otherwise."""
        loop, kicked = asyncio.get_running_loop(), 0.0
        while True:
            if self.state["on"]:
                if self.wake.is_set() or time.monotonic() - kicked > 60:
                    self.wake.clear()
                    kicked = time.monotonic()
                    await loop.run_in_executor(None, self.kick)
                try:
                    await loop.run_in_executor(None, self.close_apps)
                except Exception as e:
                    print("focus: couldn't check the apps:", repr(e), flush=True)
                try:
                    await asyncio.wait_for(self.wake.wait(), 2)
                except asyncio.TimeoutError:
                    pass
            else:
                self.wake.clear()
                await self.wake.wait()

    def view(self) -> dict:
        """What the Musiplex window shows."""
        return {"state": self.state, "here": self.state["owner"] == self.owner, "canTurnOff": self.can_turn_off,
                "canRemove": self.can_remove, "apps": [{"id": a["id"], "name": a.get("name") or a["id"]} for a in self.apps],
                "blocker": self.blocker(), "installing": self.installing, "error": self.error, "command": self.command()}


def _run_as_admin(args: str) -> str:
    """Runs PowerShell with Windows' own permission prompt, and waits for it. "" when it worked."""
    import ctypes
    from ctypes import wintypes

    class Info(ctypes.Structure):
        _fields_ = [("cbSize", wintypes.DWORD), ("fMask", wintypes.ULONG), ("hwnd", wintypes.HWND),
                    ("lpVerb", wintypes.LPCWSTR), ("lpFile", wintypes.LPCWSTR), ("lpParameters", wintypes.LPCWSTR),
                    ("lpDirectory", wintypes.LPCWSTR), ("nShow", ctypes.c_int), ("hInstApp", wintypes.HINSTANCE),
                    ("lpIDList", ctypes.c_void_p), ("lpClass", wintypes.LPCWSTR), ("hkeyClass", wintypes.HKEY),
                    ("dwHotKey", wintypes.DWORD), ("hIcon", wintypes.HANDLE), ("hProcess", wintypes.HANDLE)]
    shell = ctypes.WinDLL("shell32", use_last_error=True)
    k = ctypes.WinDLL("kernel32", use_last_error=True)
    k.WaitForSingleObject.argtypes = [wintypes.HANDLE, wintypes.DWORD]
    k.GetExitCodeProcess.argtypes = [wintypes.HANDLE, ctypes.POINTER(wintypes.DWORD)]
    k.CloseHandle.argtypes = [wintypes.HANDLE]
    i = Info()
    i.cbSize, i.fMask, i.lpVerb, i.lpParameters, i.nShow = ctypes.sizeof(Info), 0x40, "runas", args, 0
    i.lpFile = os.path.join(os.environ.get("SystemRoot", r"C:\Windows"), r"System32\WindowsPowerShell\v1.0\powershell.exe")
    if not shell.ShellExecuteExW(ctypes.byref(i)):
        return "Cancelled." if ctypes.get_last_error() == 1223 else "Windows didn't allow it."
    k.WaitForSingleObject(i.hProcess, 180_000)
    code = wintypes.DWORD()
    k.GetExitCodeProcess(i.hProcess, ctypes.byref(code))
    k.CloseHandle(i.hProcess)
    return "" if code.value == 0 else "It didn't install. Try again."
