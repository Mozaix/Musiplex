#!/usr/bin/env python3
"""Checks a home server's own protections (4.4.1): only devices at home get an answer, no other website can use it,
and sign-in keys aren't readable on the disk. Starts one of its own, on other ports, with nothing of yours in it."""
import asyncio
import json
import os
import signal
import subprocess
import time
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
OFFSET, good, bad = 4210, 0, 0


def check(name, ok):
    global good, bad
    good, bad = good + bool(ok), bad + (not ok)
    print(("  ok: " if ok else "  WRONG: ") + name, flush=True)


async def main(tmp: Path):
    os.environ.update(MUSIPLEX_CONFIG=str(tmp / "config"), MUSIPLEX_FLOATERS=str(tmp / "floaters"), MUSIPLEX_FILEBOX=str(tmp / "box"), PYTHONUTF8="1")
    (tmp / "music").mkdir()
    import musiplex_server as ms
    from aiohttp import ClientSession, WSServerHandshakeError

    class Home:                                     # only what these two need
        addresses = lambda self: ["81.2.69.140"]
        from_home, trusted_page = ms.Server.from_home, ms.Server.trusted_page
    h = Home()
    print("Who gets an answer")
    for a in ("192.168.1.5", "10.0.0.4", "172.20.1.1", "127.0.0.1", "100.101.102.103", "169.254.3.3", "::1", "fe80::1%en0", "fd7a:115c::1", "::ffff:192.168.1.5", "81.2.69.200"):
        check(f"{a} is at home", h.from_home(a))
    for a in ("8.8.8.8", "::ffff:8.8.8.8", "2001:4860:4860::8888", "172.32.0.1", "100.128.0.1", "", None, "nonsense"):
        check(f"{a!r} isn't", not h.from_home(a))
    for o in (None, "null", "file://", "http://192.168.1.5:7860", "http://localhost:7860", "http://mymac.local:7860", "http://box.tail1234.ts.net:7860", "http://nas:7860"):
        check(f"a page from {o} may", h.trusted_page(o))
    for o in ("https://evil.example", "http://8.8.8.8", "https://192.168.1.5.evil.example", "https://localhost.evil.example", "http://[oops"):
        check(f"a page from {o} may not", not h.trusted_page(o))

    print("A server of its own")
    log = open(tmp / "log", "w")
    server = subprocess.Popen([sys.executable, "-X", "faulthandler", str(HERE / "musiplex_server.py"), "--music", str(tmp / "music"), "--port-offset", str(OFFSET),
                               "--name", "A computer with a name that is far longer than the network has room for é"], stdout=log, stderr=log)
    at, ws = f"http://127.0.0.1:{7860 + OFFSET}", f"ws://127.0.0.1:{7861 + OFFSET}/"
    try:
        async with ClientSession() as http:
            started = time.time()
            while True:
                try:
                    async with http.get(at + "/ping") as r:
                        if r.status == 200:
                            break
                except OSError:
                    pass
                if server.poll() is not None or time.time() - started > 60:
                    if server.poll() is None and os.name != "nt":
                        server.send_signal(signal.SIGABRT)            # says where it hangs
                    await asyncio.sleep(1)
                    print((tmp / "log").read_text()[-4000:])
                    raise SystemExit(f"  WRONG: the server {'stopped' if server.poll() is not None else 'did not answer'} ({time.time() - started:.0f} s)")
                await asyncio.sleep(0.25)
            print(f"  (it answered after {time.time() - started:.1f} s)", flush=True)
            async with http.get(at + "/local/token") as r:
                me = await r.json()
            for origin, want in ((None, True), ("null", True), ("http://192.168.1.9:7860", True), ("https://evil.example", False)):
                try:
                    async with http.ws_connect(ws, headers={"Origin": origin} if origin else {}) as s:
                        await s.send_json({"type": "hello", "token": me["token"], "name": "Test", "deviceID": f"t{origin}", "kind": "web"})
                        got = (await s.receive_json(timeout=5)).get("type") == "welcome"
                except WSServerHandshakeError as e:
                    got = e.status != 403
                check(f"the live link, from {origin or 'an app'}: {'yes' if want else 'refused'}", got == want)
            async with http.ws_connect(ws) as s:
                await s.send_json({"type": "hello", "token": "wrong", "deviceID": "x"})
                check("a wrong key gets no further", (await s.receive_json(timeout=5)).get("type") == "denied")
            async with http.get(at + "/catalog") as r:
                check("no key, no music", r.status in (401, 403))

            print("Sign-in keys on this computer")
            keys = {"https://music.example.com": "a-very-secret-key"}
            async with http.post(at + "/local/keys", json=keys) as r:
                check("not taken from a page without Musiplex's own header", r.status == 403)
            async with http.post(at + "/local/keys", json=keys, headers={"X-Musiplex": "1"}) as r:
                check("kept", r.status == 200)
            async with http.get(at + "/local/keys") as r:
                check("and given back to this computer's window", await r.json() == keys)
            async with http.get(at + "/local/keys", headers={"Host": "evil.example"}) as r:
                check("but not to another website's name for this computer", r.status == 403)
            async with http.post(at + "/local/keys", json=["x"], headers={"X-Musiplex": "1"}) as r:
                check("something else isn't kept", r.status == 400)
            file = tmp / "config" / "online-keys.json"
            text = file.read_text()
            if os.name == "nt":
                check("encrypted by Windows", "a-very-secret-key" not in text and json.loads(text)["keys"].startswith("dpapi:"))
            else:
                check("in a file only you can open", file.stat().st_mode & 0o077 == 0)
    finally:
        server.terminate()
        server.wait(10)
        log.close()
    if bad:
        print((tmp / "log").read_text()[-3000:])
    print(f"\n{'All good' if not bad else f'{bad} WRONG'}: {good} checks.")
    return bad


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as t:
        sys.exit(1 if asyncio.run(main(Path(t))) else 0)
