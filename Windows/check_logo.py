"""Checks on a real Windows screen that picking a logo changes the app itself while it runs: the window
(and its button in the taskbar), the tray and the Start menu's shortcut (4.4; it used to change the page only).

    python Windows/check_logo.py [--shots FOLDER]"""
import io
import json
import os
import subprocess
import sys
import tempfile
import threading
import time
import traceback
from pathlib import Path

os.environ["APPDATA"] = tempfile.mkdtemp(prefix="musiplex-logo-")      # not this PC's own Musiplex
HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent / "Linux")]

import musiplex_windows as mw
import webview
from PIL import Image, ImageGrab

mw.BUNDLE = HERE.parent / "Linux"         # run from the source, the pictures are there
SHOTS = Path(sys.argv[sys.argv.index("--shots") + 1]) if "--shots" in sys.argv else None
bad: list = []


def ok(name, true, more=""):
    print(("  ok: " if true else "  WRONG: ") + name, more, flush=True)
    if not true:
        bad.append(name)


def window_icon(window):
    """The window's own icon right now, as Windows has it."""
    out = []
    from System import Action

    def read():
        from System.Drawing import Size
        from System.Drawing import Icon
        b = Icon(window.native.Icon, Size(64, 64)).ToBitmap()
        out.append([(b.GetPixel(x, y).R, b.GetPixel(x, y).G, b.GetPixel(x, y).B, b.GetPixel(x, y).A)
                    for y in range(0, b.Height, 4) for x in range(0, b.Width, 4)])
    window.native.Invoke(Action(read))
    return out[0]


def shortcut_icon():
    ps = "(New-Object -ComObject WScript.Shell).CreateShortcut($env:LNK).IconLocation"
    return subprocess.run(["powershell", "-NoProfile", "-Command", ps], env={**os.environ, "LNK": str(mw.SHORTCUT)},
                          capture_output=True, text=True, timeout=30).stdout.strip()


def shortcut_name():
    """The name on the shortcut, as Windows reads it."""
    ps = ("(New-Object -ComObject Shell.Application).Namespace((Split-Path $env:LNK)).ParseName((Split-Path $env:LNK -Leaf))"
          ".ExtendedProperty('System.AppUserModel.ID')")
    return subprocess.run(["powershell", "-NoProfile", "-Command", ps], env={**os.environ, "LNK": os.path.realpath(mw.SHORTCUT)},
                          capture_output=True, text=True, timeout=30).stdout.strip()


def run():
    code = 1
    try:
        main = mw.windows["main"]
        for _ in range(60):
            if main.evaluate_js("typeof api!=='undefined' && !!api && !!api.set_logo"):
                break
            time.sleep(0.5)
        time.sleep(3)
        seen, bars = {}, {}
        for name in ("bars", "pulse", "record"):
            before = mw.logo_file()
            main.evaluate_js(f"logo={json.dumps(name)};store.set('logo',logo);redress()")
            for _ in range(40):
                if mw.logo_file() != before:
                    break
                time.sleep(0.25)
            time.sleep(2)
            ok(f"{name}: a new icon file", mw.logo_file() != before and len(list(mw.APPDATA.glob("logo-*.ico"))) == 1, mw.logo_file())
            sizes = Image.open(io.BytesIO(mw.logo_file().read_bytes())).info.get("sizes", set())
            ok(f"{name}: sharp at every size", {(16, 16), (32, 32), (256, 256)} <= set(sizes), sorted(sizes))
            seen[name] = window_icon(main)
            tray = mw.tray_icon[0].icon.convert("RGBA").resize((16, 16)).tobytes() if mw.tray_icon else b""
            want = Image.open(io.BytesIO(mw.logo_file().read_bytes())).convert("RGBA").resize((16, 16)).tobytes()
            ok(f"{name}: in the tray", tray == want)
            shot = ImageGrab.grab().convert("RGB")
            bars[name] = shot.crop((0, shot.height - 48, shot.width * 3 // 4, shot.height)).tobytes()
            if SHOTS:
                SHOTS.mkdir(parents=True, exist_ok=True)
                ImageGrab.grab().save(SHOTS / f"logo-{name}.png")
                Image.open(io.BytesIO(mw.logo_file().read_bytes())).save(SHOTS / f"logo-{name}-icon.png")
        ok("the window shows each logo as you pick it", len({tuple(v) for v in seen.values()}) == 3)
        ok("the taskbar shows each logo as you pick it", len(set(bars.values())) == 3)
        named = shortcut_name()
        ok("the shortcut has the window's name", named == mw.APP_ID, named)
        ok("naming it again is fine", mw.name_shortcut(mw.SHORTCUT))
        at = shortcut_icon()
        ok("the Start menu's shortcut has it", at.lower().startswith(str(mw.logo_file()).lower()), at)
        code = 1 if bad else 0
        print("logo check " + ("FAILED" if bad else "passed"), flush=True)
    except Exception:
        traceback.print_exc()
    sys.stdout.flush()
    os._exit(code)


threading.Timer(110, lambda: (print("timed out", flush=True), os._exit(1))).start()
mw.name_program()
srv = mw.start_server(["--music", tempfile.mkdtemp(prefix="musiplex-music-")])
for _ in range(60):
    if mw.running():
        break
    time.sleep(0.25)
api = mw.Api()
main = webview.create_window("Musiplex", mw.URL + "app", width=900, height=640, js_api=api)
mw.windows["main"] = main
main.events.shown += lambda: (mw.use_logo(main), mw.color_title(main))
mw.tray(api, srv)
main.events.loaded += lambda: threading.Thread(target=run, daemon=True).start() if not getattr(run, "on", None) and not setattr(run, "on", 1) else None
webview.start()
