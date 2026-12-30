"""Checks the notch on a real Windows screen: its window is exactly as big as the notch, and
nothing around it is covered (4.3 first shipped with a gray 200×100 box over the browser's tabs).

    python Windows/check_notch.py [--old] [--shots FOLDER]

Opens a green window over the whole screen and the notch over that, then looks at the pixels.
--old: with the window library's own smallest size, as it was; then the check has to find the box."""
import os
import sys
import threading
import time
import traceback
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent / "Linux")]
import ctypes

import musiplex_windows as mw
import webview
from PIL import ImageGrab

OLD = "--old" in sys.argv
SHOTS = Path(sys.argv[sys.argv.index("--shots") + 1]) if "--shots" in sys.argv else None
if OLD:
    real = webview.create_window
    webview.create_window = lambda *a, **k: real(*a, **{n: v for n, v in k.items() if n != "min_size"})


class Quiet(mw.Api):
    def notch(self, *_):            # the page asks for its own size; here the check does
        pass


class RECT(ctypes.Structure):
    _fields_ = [("l", ctypes.c_long), ("t", ctypes.c_long), ("r", ctypes.c_long), ("b", ctypes.c_long)]


def look(name, size):
    """What's wrong with the notch at this size (nothing: an empty list)."""
    mw.notch_shape.go(size)
    time.sleep(2)
    shape, bad = mw.notch_shape, []
    left, top, width, scale = shape.screen()
    w, h = round(size[0] * scale), round(size[1] * scale)
    r = RECT()
    ctypes.windll.user32.GetWindowRect(ctypes.c_void_p(shape.hwnd), ctypes.byref(r))
    if abs(r.r - r.l - w) > 1 or abs(r.b - r.t - h) > 1:
        bad.append(f"window is {r.r - r.l}x{r.b - r.t}, the notch is {w}x{h}")
    x = left + (width - w) // 2
    if abs(r.l - x) > 1 or r.t != top:
        bad.append(f"window is at {r.l},{r.t}, not {x},{top}")
    shot = ImageGrab.grab().convert("RGB")
    if SHOTS:
        SHOTS.mkdir(parents=True, exist_ok=True)
        shot.save(SHOTS / f"{'old-' if OLD else ''}{name}.png")
    green = lambda px: px[1] > 150 and px[0] < 90 and px[2] < 90
    around = [(px, py) for px in range(max(0, x - 60), min(shot.width, x + w + 120), 3)
              for py in range(1, min(shot.height, h + 130), 3) if px < x - 2 or px > x + w + 2 or py > h + 2]
    covered = [p for p in around if not green(shot.getpixel(p))]
    if covered:
        bad.append(f"{len(covered)} of {len(around)} spots around it are covered, e.g. {covered[0]} is {shot.getpixel(covered[0])}")
    if green(shot.getpixel((x + w // 2, max(1, h // 2)))):
        bad.append("the notch itself isn't there")
    edge = [shot.getpixel((px, py)) for px in range(x + w - 18, x + w - 6) for py in range(1, max(2, min(h - 1, 5)))]
    if any(min(px) > 120 for px in edge):
        bad.append("a scroll bar shows in it")
    print(f"{name} {size}, screen {shot.size}, scale {scale}:", "; ".join(bad) or "good", flush=True)
    return bad


def run():
    code = 1
    try:
        for _ in range(60):
            if mw.running():
                break
            time.sleep(0.25)
        else:
            raise RuntimeError("the server didn't start")
        mw.make_notch(Quiet())             # the real page, from the real server
        time.sleep(6)
        found = []
        for name, size in (("small", mw.NOTCH_SMALL), ("idle", mw.NOTCH_IDLE), ("open", mw.NOTCH_OPEN), ("idle-again", mw.NOTCH_IDLE)):
            found += look(name, size)
        code = (0 if found else 1) if OLD else (1 if found else 0)
        print("the old bug is caught" if OLD and found else "the old bug was NOT caught" if OLD else "notch check passed" if not found else "notch check FAILED", flush=True)
    except Exception:
        traceback.print_exc()
    sys.stdout.flush()
    os._exit(code)


threading.Timer(90, lambda: (print("timed out", flush=True), os._exit(1))).start()
mw.start_server([])
back = webview.create_window("Behind", html="<body style='margin:0;background:#00c800'>", fullscreen=True, background_color="#00c800")
back.events.shown += lambda: threading.Thread(target=run, daemon=True).start()
webview.start()
