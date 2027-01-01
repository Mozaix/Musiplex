"""Checks that servers can be chained: three real ones on this computer, a main server and two backups,
linked as over Tailscale (4.4). The same check runs on Linux, Windows and a Mac.

    python Linux/cloud/check_servers.py

Songs have names and dates that not every kind of computer can keep as they are; every server must
end up with the same songs, the same IDs (playlists go by them) and the same accounts, and then
stay quiet instead of copying the same files again."""
from __future__ import annotations

import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent)]
import musiplex_server  # noqa: E402
import pair_code  # noqa: E402

CLOUD = HERE / "musiplex_cloud.py"
ROOT = Path(tempfile.mkdtemp(prefix="musiplex-chain-"))
NT = os.name == "nt"



def three() -> list[str]:
    """Stand-ins for three Tailscale addresses. (A Mac has only 127.0.0.1, unless more were added.)"""
    ips = ["127.0.0.2", "127.0.0.3", "127.0.0.4"]
    try:
        for ip in ips:
            with socket.socket() as s:
                s.bind((ip, 0))
        return ips
    except OSError:
        return ["127.0.0.1"] * 3


IPS = three()
PORTS = [18780, 18880, 18980]
NAMES = ["main", "second", "third"]
running: dict[int, subprocess.Popen] = {}
passed = 0


def ok(what: str, yes, more=""):
    global passed
    if not yes:
        raise AssertionError(f"{what} {more}")
    passed += 1
    print("  ok:", what, flush=True)


def until(what: str, test, seconds: float = 25):
    end, last = time.time() + seconds, None
    while time.time() < end:
        try:
            last = test()
            if last:
                return ok(what, True)
        except (OSError, ValueError, KeyError) as e:
            last = e
        time.sleep(0.3)
    ok(what, False, f"(last: {last!r})")


def env(i: int) -> dict:
    return dict(os.environ, MUSIPLEX_PAIR_TEST="1", MUSIPLEX_PAIR_TAILNET=IPS[i], MUSIPLEX_PAIR_EVERY="1", PYTHONUTF8="1",
                MUSIPLEX_BACKEND_BASE=str(1100 + 100 * i),
                MUSIPLEX_PAIR_MAIN=f"http://{IPS[0]}:{PORTS[0]}")


def cloud(i: int, *args, text: str | None = None, fine=True) -> str:
    got = subprocess.run([sys.executable, str(CLOUD), "--data", str(ROOT / NAMES[i]), "--port", str(PORTS[i]), *args],
                         input=text, capture_output=True, text=True, encoding="utf-8", env=env(i), timeout=40)
    if fine and got.returncode:
        raise AssertionError(f"{args[0]} on {NAMES[i]}: {got.stdout}{got.stderr}")
    return got.stdout + got.stderr


def start(i: int):
    log = open(ROOT / f"{NAMES[i]}.log", "ab")
    running[i] = subprocess.Popen([sys.executable, str(CLOUD), "--data", str(ROOT / NAMES[i]), "--port", str(PORTS[i]), "serve"],
                                  stdout=log, stderr=log, stdin=subprocess.DEVNULL, env=env(i))
    log.close()


def stop(i: int):
    p = running.pop(i, None)
    if not p:
        return
    if NT:
        subprocess.run(["taskkill", "/PID", str(p.pid), "/T", "/F"], capture_output=True)
    else:
        p.terminate()
    p.wait(20)


def call(i: int, path: str, body: dict | None = None, **headers):
    req = urllib.request.Request(f"http://{IPS[i]}:{PORTS[i]}{path}", data=None if body is None else json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json", **headers})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())


def music(i: int) -> Path:
    return ROOT / NAMES[i] / "users" / "owner1" / "Music"


def disk(rel: str) -> str:
    return musiplex_server.disk_name(rel) if NT else rel


def songs(i: int) -> dict[str, bytes]:
    root = music(i)
    return {(musiplex_server.real_name(p.relative_to(root).as_posix()) if NT else p.relative_to(root).as_posix()): p.read_bytes()
            for p in root.rglob("*.mp3")} if root.exists() else {}


def put(i: int, rel: str, data: bytes, ns: int):
    p = music(i) / disk(rel)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_bytes(data)
    os.utime(p, ns=(ns, ns))


def ids(i: int) -> set[str]:
    f = ROOT / NAMES[i] / "users" / "owner1" / "config" / "musiplex" / "library.json"
    text = f.read_text(encoding="utf-8")
    return set(re.findall(r'"id": ?"([0-9a-f]{16})"', text)) | set(re.findall(r'"([0-9a-f]{16})": ?\{', text))


def use(i: int) -> bool:
    """Someone's own server starts when they first use it there."""
    t = call(i, "/account/login", {"user": "owner1", "password": "test-pass-111", "device": "x"})["token"]
    try:
        urllib.request.urlopen(f"http://{IPS[i]}:{PORTS[i]}/library/files?t={t}", timeout=10).read()
    except urllib.error.HTTPError as e:
        return e.code == 404                   # (the app's own addresses vary: it's running)
    return True


def copies(i: int) -> int:
    return (ROOT / f"{NAMES[i]}.log").read_text(encoding="utf-8", errors="replace").count("From the other server")


def check():
    print("Pairing codes")
    for ip in ("100.64.0.0", "100.101.102.103", "100.127.255.255"):
        code = pair_code.make(ip, 8780, b"\x01\x02\xff\x00\x05\x06")
        ok(f"a Tailscale code holds {ip}", pair_code.read(code.lower().replace("-", " "), None) == (ip, 8780, "0102ff000506")
           and pair_code.tidy(code) == code and len(code) == 24, code)
    home = pair_code.make("192.168.1.23", 443, bytes(6))
    ok("a home code still works", pair_code.read(home, "192.168.1.9")[:2] == ("192.168.1.23", 443))
    for bad in (code[:-1] + ("0" if code[-1] != "0" else "1"), "Z" * 20):
        try:
            pair_code.read(bad, None)
            ok("a typo is caught", False, bad)
        except ValueError as e:
            ok("a typo is caught", "typo" in str(e))

    print("Song IDs")
    for left, right in (("C:\\Data\\users\\a\\Music", "/srv/users/a/Music"), ("/srv/users/a/Music", "C:\\Data\\users\\a\\Music")):
        musiplex_server.ID_FROM = musiplex_server.ID_AS = None
        first = musiplex_server.track_id(left + ("\\B\\C.mp3" if "\\" in left else "/B/C.mp3"))
        musiplex_server.ID_FROM, musiplex_server.ID_AS = right.replace("\\", os.sep).replace("/", os.sep), left
        ok("the same on a computer that writes folders the other way",
           musiplex_server.track_id(musiplex_server.ID_FROM + os.sep + "B" + os.sep + "C.mp3") == first)
    musiplex_server.ID_FROM = musiplex_server.ID_AS = None
    for name in ('AC/DC: Live "77"/What?*.mp3', "Con/aux.mp3", "End. /Fine.mp3", "Normal/Ünï.mp3"):
        d = musiplex_server.disk_name(name)
        ok(f"{name} can be written on Windows", musiplex_server.real_name(d) == name and not re.search(r'[<>:"|?*]|[. ](/|$)', d))

    print("Joining")
    cloud(0, "tailscale")
    cloud(0, "adduser", "owner1", "--password-stdin", "--email", "", text="test-pass-111\n")
    old = time.time_ns() - 3600 * 10**9
    put(0, "Plain/Song.mp3", b"one" * 900, old // 1000 * 1000 + 123)             # a time Windows can't keep exactly
    put(0, "AC-DC: Live/What? .mp3", b"two" * 900, old + 77)
    put(0, "Case/Hello.mp3", b"three" * 900, old + 1)
    start(0)
    until("the main server answers on its Tailscale address", lambda: urllib.request.urlopen(f"http://{IPS[0]}:{PORTS[0]}/ping", timeout=2).read())
    for i in (1, 2):
        code = re.search(r"[0-9A-Z]{4}(-[0-9A-Z]{1,4}){3,}", cloud(0, "pair")).group()
        ok(f"the {NAMES[i]} server joins", "Joined" in cloud(i, "join", code, "--here", str(PORTS[i])))
        start(i)
    for i in (1, 2):
        until(f"the {NAMES[i]} server has every song", lambda: songs(i) == songs(0) and len(songs(0)) == 3, 40)
        until(f"sign-in works on the {NAMES[i]} one", lambda: call(i, "/account/login", {"user": "owner1", "password": "test-pass-111", "device": "x"}).get("token"))
    listed = lambda i: json.loads((ROOT / NAMES[i] / "accounts.json").read_text(encoding="utf-8"))["settings"].get("servers")
    every = [f"http://{IPS[i]}:{PORTS[i]}" for i in range(3)]
    until("the apps are told all three addresses", lambda: all(listed(i) == every for i in range(3)))
    until("the two backups know each other", lambda: all(json.loads((ROOT / NAMES[i] / "node.json").read_text())["others"] for i in (1, 2)))

    print("Song IDs, for real")
    until("the main server knows its songs", lambda: use(0) and len(ids(0)) >= 3, 60)
    for i in (1, 2):
        until(f"music starts on the {NAMES[i]} one", lambda: use(i), 60)
        until(f"they're the same on the {NAMES[i]} one", lambda: ids(i) == ids(0))

    print("Quiet afterwards")
    time.sleep(3)
    before = [json.loads((ROOT / n / ".pair" / "index.json").read_text())["files"] for n in NAMES]
    rels = [r for r in before[0] if r.endswith(".mp3")]
    ok("every server gives a song the same time", len(rels) == 3 and all(b.get(r) == before[0][r] for b in before for r in rels), str(before)[:600])
    count = [copies(i) for i in range(3)]
    spent = [(music(i) / disk("Plain/Song.mp3")).stat().st_ctime_ns for i in range(3)]
    time.sleep(6)
    ok("nothing is copied again", [copies(i) for i in range(3)] == count, str(count))
    ok("or written again", [(music(i) / disk("Plain/Song.mp3")).stat().st_ctime_ns for i in range(3)] == spent)

    print("Changes")
    (music(0) / disk("Case/Hello.mp3")).rename(music(0) / disk("Case/HELLO.mp3"))
    os.utime(music(0) / disk("Case/HELLO.mp3"))
    until("a song whose name only changed its capitals is still there", lambda: all({r.casefold() for r in songs(i)} == {r.casefold() for r in songs(0)} for i in range(3)))
    time.sleep(6)
    ok("and stays there", all(len(songs(i)) == 3 for i in range(3)), str([list(songs(i)) for i in range(3)]))
    (music(1) / disk("Plain/Song.mp3")).unlink()
    until("one deleted on a backup goes everywhere", lambda: all("Plain/Song.mp3" not in songs(i) for i in range(3)))

    print("With the main server off")
    stop(0)
    put(2, "New/Here.mp3", b"four" * 900, time.time_ns() - 60 * 10**9)
    until("the backups still copy from each other", lambda: "New/Here.mp3" in songs(1))
    ok("and sign people in", call(1, "/account/login", {"user": "owner1", "password": "test-pass-111", "device": "y"}).get("token"))
    start(0)
    until("the main one catches up", lambda: "New/Here.mp3" in songs(0))

    print("Security, from every server at once (4.4.1)")
    before = call(0, f"/account/security?t={call(0, '/account/login', {'user': 'owner1', 'password': 'test-pass-111', 'device': 'y'})['token']}")["today"]["wrong"]
    for i in range(3):
        try:
            call(i, "/account/login", {"user": "owner1", "password": "not-it-at-all", "device": "z"})
        except urllib.error.HTTPError:
            pass
    t = call(0, "/account/login", {"user": "owner1", "password": "test-pass-111", "device": "z"})["token"]
    seen = call(0, f"/account/security?t={t}")
    ok("wrong tries at all three are in one list", seen["today"]["wrong"] == before + 3 and seen["servers"] == 3 and seen["missing"] == 0, str(seen)[:600])
    ok("each keeps its own", all(not (ROOT / n / ".pair" / "index.json").read_text().count(".security") for n in NAMES))

    print("Safety")
    for i, body in ((0, {"code": "00", "url": every[1], "secret": "x" * 64, "port": 1}),):
        try:
            call(i, "/pair/hello", body)
            ok("a wrong code is refused", False)
        except urllib.error.HTTPError as e:
            ok("a wrong code is refused", e.code == 403)
    if len(set(IPS)) == 3:
        out = cloud(0, "unpair", IPS[2])
        until("a backup can be taken out by its address", lambda: listed(0) == every[:2], 15) if "is out" in out else ok("unpair", False, out)


code = 1
try:
    check()
    print(f"All good: {passed} checks.")
    code = 0
except Exception as e:                                       # noqa: BLE001
    print("FAILED:", type(e).__name__, e)
    for n in NAMES:
        f = ROOT / f"{n}.log"
        print(f"---- {n}\n", f.read_text(encoding="utf-8", errors="replace")[-1800:] if f.exists() else "")
        for own in (ROOT / n / "users").glob("*/server.log"):
            print(f"-- {n}: {own.parent.name}'s own server\n", own.read_text(encoding="utf-8", errors="replace")[-1800:])
finally:
    for i in list(running):
        stop(i)
    time.sleep(0.5)
    shutil.rmtree(ROOT, ignore_errors=True)
sys.exit(code)
