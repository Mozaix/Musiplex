"""Checks Settings › Security (4.4.1) against a real server on this computer.

    python Linux/cloud/check_security.py          (its parts at the same time, each with a server of its own)
    python Linux/cloud/check_security.py signin   (one of them)

Pretend visitors from the internet guess passwords, look for other programs and get blocked. The owner
must see all of it, someone else only what was about their own account, and nobody without a sign-in
anything. Nothing anyone typed may be kept."""
from __future__ import annotations

import asyncio
import concurrent.futures
import json
import os
import re
import shutil
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = Path(tempfile.mkdtemp(prefix="musiplex-security-"))
PARTS = ("watch", "signin", "page", "links", "bots", "checklist", "host")
PART = sys.argv[1] if len(sys.argv) > 1 else ""
DATA, PORT = ROOT / "data", 19280 + (PARTS.index(PART) if PART else 0)
ENV = dict(os.environ, PYTHONUTF8="1", MUSIPLEX_BACKEND_BASE=str(1500 + 40 * (PORT - 19280)), MUSIPLEX_FIREWALL_STATUS=str(ROOT / "guard.json"))
GUESSER, BOT, FAMILY, ME = "8.8.4.4", "9.9.9.9", "1.0.0.1", "192.168.1.20"
SECRET = "Sup3r-Secret-Guess"
passed, server = 0, None


def ok(what: str, yes, more=""):
    global passed
    if not yes:
        raise AssertionError(f"{what} {more}")
    passed += 1
    print("  ok:", what, flush=True)


HEAD: dict = {}          # the last answer's headers


def ask(path: str, body: dict | None = None, at: str = ME, method: str | None = None, **more):
    global HEAD
    req = urllib.request.Request(f"http://127.0.0.1:{PORT}{path}", data=None if body is None else json.dumps(body).encode(), method=method,
                                 headers={"Content-Type": "application/json", "X-Forwarded-For": at,
                                          **{k.replace("_", "-"): v for k, v in more.items()}})
    try:
        with urllib.request.urlopen(req, timeout=40) as r:
            raw, status, HEAD = r.read(), r.status, r.headers
    except urllib.error.HTTPError as e:
        raw, status, HEAD = e.read(), e.code, e.headers
    try:
        return status, json.loads(raw)
    except ValueError:
        return status, {}


def start():
    global server
    log = open(ROOT / "log", "ab")
    server = subprocess.Popen([sys.executable, str(HERE / "musiplex_cloud.py"), "--data", str(DATA), "--port", str(PORT), "serve"],
                              stdout=log, stderr=log, stdin=subprocess.DEVNULL, env=ENV)
    log.close()
    for _ in range(100):
        try:
            if ask("/ping")[0] == 200:
                return
        except OSError:
            time.sleep(0.2)
    raise AssertionError("the server didn't start")


def stop():
    if os.name == "nt":
        subprocess.run(["taskkill", "/PID", str(server.pid), "/T", "/F"], capture_output=True)
    else:
        server.terminate()
    server.wait(20)


def login(user, password, at, device="Test"):
    return ask("/account/login", {"user": user, "password": password, "device": device}, at)


async def live(token: str):
    """The live link: other websites, no key, a broken key, too many, and one that says too much."""
    import aiohttp
    url = f"ws://127.0.0.1:{PORT}/ws"
    hello = json.dumps({"type": "hello", "token": token, "name": "T", "deviceID": "t", "kind": "web"})
    async with aiohttp.ClientSession() as http:
        async def join(text=hello, **headers):
            ws = await http.ws_connect(url, headers={"X-Forwarded-For": ME, **{k.replace("_", "-"): v for k, v in headers.items()}})
            await ws.send_str(text)
            return ws, await ws.receive(timeout=40)
        for origin, fine in (("https://evil.example", False), ("https://127.0.0.1.evil.example", False), ("file://", True), ("null", True),
                             ("http://127.0.0.1:7860", True), (f"http://127.0.0.1:{PORT}", True)):
            try:
                ws, first = await join(Origin=origin)
                good = json.loads(first.data)["type"] == "welcome"
                await ws.close()
            except aiohttp.WSServerHandshakeError as e:
                good = e.status != 403
            ok(f"from {origin}: {'yes' if fine else 'no'}", good is fine)
        ws, first = await join()
        welcome = json.loads(first.data)
        ok("brings a key for songs and covers", welcome["token"] == token and welcome["ticket"].startswith("s1.") and welcome["ticketUntil"] > time.time() + 40000)
        for bad in ("{}", "not json", "[1]", json.dumps({"type": "hello"}), json.dumps({"type": "hello", "token": "x" * 43}),
                    json.dumps({"type": "hello", "token": "cookie"}), json.dumps({"type": "hello", "token": welcome["ticket"]})):
            other, answer = await join(bad)
            assert json.loads(answer.data) == {"type": "denied", "signIn": True} and (await other.receive(timeout=5)).type != aiohttp.WSMsgType.TEXT, bad
        ok("nobody gets in without a key, or with a ticket", True)
        quiet = []
        try:
            for _ in range(30):
                quiet.append(await http.ws_connect(url, headers={"X-Forwarded-For": "9.9.9.40"}))
        except aiohttp.WSServerHandshakeError as e:
            ok("links that say nothing: 16 from one address", len(quiet) == 16 and e.status == 429, len(quiet))
        for x in quiet:
            await x.close()
        many = [ws] + [(await join(hello.replace('"t"', f'"t{i}"')))[0] for i in range(41)]
        async with asyncio.timeout(10):
            while not many[0].closed:
                await many[0].receive()
        ok("more than 40 at once: the oldest makes room, the newest stays", many[0].closed and not many[-1].closed)
        loud = many[-1]
        try:
            for _ in range(4000):
                await loud.send_str('{"type":"nothing"}')
        except (ConnectionError, RuntimeError):
            pass
        async with asyncio.timeout(20):
            while not loud.closed:
                await loud.receive()
        ok("one that floods is cut off", loud.closed)
        for x in many:
            await x.close()


def begin():
    global token, see, row
    for name in ("owner1", "guest1"):
        subprocess.run([sys.executable, str(HERE / "musiplex_cloud.py"), "--data", str(DATA), "--port", str(PORT), "adduser", name,
                        "--password-stdin", "--email", ""], input="test-pass-111\n", text=True, env=ENV, check=True, capture_output=True, timeout=40)
    (ROOT / "guard.json").write_text(json.dumps({"active": True, "blocked": 1234}))
    start()
    token = login("owner1", "test-pass-111", ME, "My iPhone")[1]["token"]
    see = lambda t=token, at=ME: ask(f"/account/security?t={t}", at=at)[1]
    row = lambda r, a: next((x for x in r["sources"] if x["address"] == a), None)


def watch():

    print("To begin with")
    r = see()
    ok("nothing yet", r["today"] == {"wrong": 0, "refused": 0, "probe": 0, "limited": 0} and r["sources"] == [] and r["blocks"] == 0, r)
    ok("this sign-in is listed", [(x["device"], x["how"], x["home"], x["you"], x["on"], x["here"]) for x in r["signins"]] ==
       [("My iPhone", "password", True, True, True, True)], r["signins"])
    ok("what the computer's guard stopped is there", r["guard"] == 1234)
    ok("no sign-in, no list", ask("/account/security")[0] == 401 and ask("/account/security?t=wrong")[0] == 401)
    ok("nor for someone who says they're a paired server", ask("/pair/security?user=owner1", at="9.9.9.10")[0] == 403)

    print("Someone guessing")
    login("nobody-here", SECRET, FAMILY)
    login("guest1", SECRET, FAMILY)
    r = see()
    f = row(r, FAMILY)
    ok("two wrong passwords, one of them at guest1", f["wrong"] == 2 and f["names"] == ["guest1"] and not f["blocked"] and not f["home"], f)
    ask("/account/signup", {"user": "x1", "password": SECRET, "invite": "AAAA-BBBB-CCCC"}, FAMILY)
    ok("a wrong invite code counts", row(see(), FAMILY)["wrong"] == 3)
    with concurrent.futures.ThreadPoolExecutor(24) as pool:
        got = [x[0] for x in pool.map(lambda _: login("owner1", SECRET, GUESSER), range(24))]
    ok("many at once never get in", set(got) <= {401, 429}, got)
    ok("and the next is refused, even with the right password", login("owner1", "test-pass-111", GUESSER)[0] == 429)
    r = see()
    g = row(r, GUESSER)
    ok("the address shows as blocked, once", g["blocked"] and g["blocks"] == 1 and r["blocks"] == 1, g)
    ok("every try is counted", g["wrong"] + g["refused"] == 25 and g["refused"] >= 1, g)
    ok("it's first in the list", r["sources"][0]["address"] == GUESSER)
    ok("the owner still gets in from home", login("owner1", "test-pass-111", ME, "My iPad")[0] == 200)
    right = see()
    ok("a right password isn't a wrong try", row(right, ME) is None and right["today"]["wrong"] == r["today"]["wrong"])

    print("Bots")
    for p in ("/wp-login.php", "/.env", "/admin", "/cgi-bin/luci"):
        ask(p, at=BOT)
    for p in ("/favicon.ico", "/robots.txt", "/apple-touch-icon.png", "/local/status", "/.well-known/x", "/", "/app", "/ping"):
        ask(p, at="9.9.9.11")
    ask(f"/something-newer?t={token}", at="9.9.9.12")
    r = see()
    ok("looking for other programs is counted", row(r, BOT)["probe"] == 4 and r["today"]["probe"] == 4, r["today"])
    ok("a browser opening the page isn't", row(r, "9.9.9.11") is None and row(r, "9.9.9.12") is None)

    print("Someone with their own account")
    guest = login("guest1", "test-pass-111", "1.1.1.1", "Guest's phone")[1]["token"]
    r = see(guest, "1.1.1.1")
    ok("sees tries at their account only", [(x["address"], x["wrong"]) for x in r["sources"]] == [(FAMILY, 1)] and r["month"] == {"wrong": 1}, r)
    ok("and their own sign-ins only", [x["user"] for x in r["signins"]] == ["guest1"] and "guard" not in r and "blocks" not in r)
    ok("the owner doesn't see theirs", all(x["user"] == "owner1" for x in see()["signins"]))
    code = ask(f"/account/invite?t={token}", {})[1]["code"]
    ok("someone joins", ask("/account/signup", {"user": "newbie", "password": "test-pass-222", "invite": code, "device": "Laptop"}, "1.1.1.2")[0] == 200)
    ok("the owner sees that", [(x["user"], x["device"]) for x in see()["signins"] if x["how"] == "invite"] == [("newbie", "Laptop")])
    ask(f"/account/signout-others?t={token}", {})
    ok("a device that was signed out says so", [x["on"] for x in see()["signins"] if x["device"] == "My iPad"] == [False])

    print("Kept")
    before = see()
    if os.name != "nt":                          # Windows ends it without a word: at most a minute is lost there
        stop()
        start()
        after = see()
        ok("the same after a restart", {k: after[k] for k in ("today", "sources", "signins", "blocks")} ==
           {k: before[k] for k in ("today", "sources", "signins", "blocks")})
        ok("only this server can read the file", (DATA / ".security.json").stat().st_mode & 0o77 == 0)
    text = (DATA / ".security.json").read_text(encoding="utf-8")
    ok("nothing anyone typed is in it", SECRET not in text and "nobody-here" not in text and "wp-login" not in text and token not in text)

    flood()


def signin():
    print("Two-step sign-in")
    from musiplex_shield import STEP, totp
    code_now = lambda k, ahead=0: totp(k, int(time.time()) // STEP + ahead)
    phone = login("owner1", "test-pass-111", ME, "Phone")[1]["token"]
    two = lambda what, body, t=phone, at=ME: ask(f"/account/twostep/{what}?t={t}", body, at)
    ok("needs the password to turn on", two("begin", {"password": "not-this-one"})[0] == 403 and two("begin", {}, "wrong")[0] == 401)
    status, new = two("begin", {"password": "test-pass-111"})
    ok("gives a key for an authenticator app", status == 200 and re.fullmatch(r"[A-Z2-7]{32}", new["key"]) and new["link"].startswith("otpauth://totp/"), new)
    ok("isn't on before the first code", login("owner1", "test-pass-111", ME)[0] == 200 and two("on", {"code": "000000"})[0] == 400)
    status, got = two("on", {"code": code_now(new["key"], -1)})
    ok("then it's on, with 8 recovery codes", status == 200 and len(set(got["codes"])) == 8, got)
    status, r = login("owner1", "test-pass-111", ME)
    ok("the password alone isn't enough", status == 401 and r.get("twoStep") is True and "token" not in r, r)
    sign = lambda code, at=ME, pw="test-pass-111": ask("/account/login", {"user": "owner1", "password": pw, "code": code, "device": "Two"}, at)
    used = code_now(new["key"])
    ok("with the code it is", sign(used)[0] == 200)
    ok("the same code doesn't work twice", sign(used)[0] == 401)
    ok("a wrong password says nothing about codes", "twoStep" not in sign("123456", pw="wrong-pass-999")[1])
    ok("an older app: the code right after the password", login("owner1", "test-pass-111" + code_now(new["key"], 1), ME)[0] == 200)
    ok("a recovery code works once", sign(got["codes"][0].lower())[0] == 200 and sign(got["codes"][0])[0] == 401)
    tries = [sign(f"{i:06d}", "8.8.8.8") for i in range(7)]
    ok("five wrong codes and it stops, though the password is right", [x[0] for x in tries] == [401] * 7 and "15 minutes" in tries[-1][1]["error"], tries)
    ok("not for the person's own address", sign(got["codes"][1])[0] == 200)
    seen = see(phone)
    ok("the owner sees someone has the password", any(x["what"] == "right password, wrong code" and x["from"] == "8.8.8.8" for x in seen["events"]), seen["events"])
    ok("changing the password asks for the code", ask(f"/account/password?t={phone}", {"old": "test-pass-111", "new": "another-pass-5"})[1].get("twoStep") is True)
    ok("a well-known password is refused", ask(f"/account/password?t={phone}", {"old": "test-pass-111", "new": "Password123!", "code": got["codes"][2]})[0] == 400)
    ok("turning it off needs both", two("off", {"password": "test-pass-111"})[0] == 403 and two("off", {"password": "test-pass-111", "code": got["codes"][3]})[0] == 200)
    ok("and then the password is enough again", login("owner1", "test-pass-111", ME)[0] == 200)
    accounts = (DATA / "accounts.json").read_text(encoding="utf-8")
    ok("no recovery code is kept as it is", not any(c in accounts for c in got["codes"]))

    log({"two-step sign-in turned on", "two-step sign-in turned off", "right password, wrong code", "recovery code used", "signed in"},
        new["key"], used, *got["codes"], phone)


def page():
    print("The page's cookie, and other websites")
    web = {"Origin": f"https://127.0.0.1:{PORT}", "X_Forwarded_Proto": "https", "X_Musiplex": "page"}
    status, r = ask("/account/login", {"user": "owner1", "password": "test-pass-111", "device": "Browser"}, **web)
    jar = HEAD.get("Set-Cookie", "")
    ok("its key is in a cookie no script can read", status == 200 and r["token"] == "cookie" and jar.startswith("__Host-musiplex=")
       and all(x in jar for x in ("HttpOnly", "Secure", "SameSite=Strict", "Path=/")), jar)
    cookie = {"Cookie": jar.split(";")[0], "X_Forwarded_Proto": "https"}
    ok("the page is signed in with it", ask("/account/me", **cookie)[1].get("user") == "owner1")
    ok("without HTTPS it's no use", ask("/account/me", Cookie=cookie["Cookie"])[0] == 401)
    evil = {**cookie, "Origin": "https://evil.example"}
    ok("another website can't use it", ask("/account/invite", {}, **evil)[0] == 403 and ask("/account/me", **evil)[0] == 403)
    ok("nor read anything", ask("/ping", Origin="https://evil.example")[0] == 200 and HEAD.get("Access-Control-Allow-Origin") is None)
    ok("nor with no Origin at all, to change something", ask("/account/invite", {}, **cookie)[0] == 401)
    ok("the apps' own pages can", all(ask("/ping", Origin=x)[0] == 200 and HEAD.get("Access-Control-Allow-Origin") == "*"
                                      and not HEAD.get("Access-Control-Allow-Credentials") for x in ("null", "file://", "http://localhost:7860")))
    old = login("owner1", "test-pass-111", ME, "Old page")[1]["token"]
    ok("a page from before trades its key for one", ask("/account/cookie", {}, Authorization=f"Bearer {old}", **web)[1] == {"cookie": True}
       and HEAD.get("Set-Cookie", "").startswith(f"__Host-musiplex={old};"))
    ok("signing out takes it away", ask("/account/logout", {}, **{**web, "Cookie": cookie["Cookie"]})[0] == 200
       and "Max-Age=0" in HEAD.get("Set-Cookie", "") and ask("/account/me", **cookie)[0] == 401)

    print("Keys for songs and covers")
    old = login("owner1", "test-pass-111", ME, "Player")[1]["token"]
    ticket = ask("/account/ticket", Authorization=f"Bearer {old}")[1]["ticket"]
    settled = time.time() + 40
    while (got := ask(f"/art/none?t={ticket}")[0]) in (502, 503) and time.time() < settled:
        time.sleep(0.5)
    ok("one opens songs and covers", got == 404, got)
    ok("and nothing else", all(ask(f"{x}?t={ticket}")[0] == 401 for x in ("/catalog", "/account/me", "/account/security", "/library/files"))
       and ask(f"/library/add?t={ticket}&path=a.mp3", {})[0] == 401 and ask(f"/file/x.mp3?t={ticket}", {})[0] == 401)
    part = ticket.split(".")
    ok("not when it's changed", ask(f"/art/none?t={part[0]}.{int(part[1]) + 86400}.{part[2]}.{part[3]}")[0] == 401
       and ask(f"/art/none?t={ticket[:-1]}{'0' if ticket[-1] != '0' else '1'}")[0] == 401)
    ok("nor after signing out", ask("/account/logout", {}, Authorization=f"Bearer {old}")[0] == 200 and ask(f"/art/none?t={ticket}")[0] == 401)

    log({"another website refused", "not signed in", "signed out"}, old, ticket, jar.split(";")[0].split("=", 1)[1])


def links():
    print("Live links")
    asyncio.run(live(login("owner1", "test-pass-111", ME, "Links")[1]["token"]))
    log({"live link refused", "too many live links", "live link flooded"}, token)


def bots():
    print("Bots, turned away")
    phone = login("owner1", "test-pass-111", ME, "Phone")[1]["token"]
    for i in range(9):
        ask(f"/old/phpmyadmin{i}", at="9.9.9.20")
    ok("nothing answers one any more", ask("/", at="9.9.9.20")[0] == 403 and login("owner1", "test-pass-111", "9.9.9.20")[0] == 403)
    ok("someone signed in there still can", ask(f"/account/me?t={phone}", at="9.9.9.20")[0] == 200 and ask("/ping", at="9.9.9.20")[0] == 200)
    for i in range(12):
        ask(f"/old/phpmyadmin{i}", at="192.168.1.77")
    ok("someone at home never is", ask("/ping", at="192.168.1.77")[0] == 200)
    with concurrent.futures.ThreadPoolExecutor(16) as pool:
        got = [x[0] for x in pool.map(lambda _: ask("/ping", at="9.9.9.30"), range(200))]
    ok("a flood from one address is slowed down", got.count(429) > 60 and got.count(200) >= 80, (got.count(200), got.count(429)))
    ok("and nobody else is", ask("/ping", at="9.9.9.31")[0] == 200)
    with concurrent.futures.ThreadPoolExecutor(16) as pool:
        got = [x[0] for x in pool.map(lambda _: ask(f"/account/options?t={phone}", at="1.1.1.9"), range(400))]
    ok("someone signed in can ask for a lot", set(got) == {200}, set(got))

    for _ in range(3):
        login("owner1", SECRET, "9.9.9.50")
    log({"address blocked", "looked for another program", "too much at once", "wrong password or code"}, phone, many=50)


def checklist():
    """musiplex-cloud verify, through HTTPS made here: it must see what's right, and what's wrong."""
    print("The checklist")
    if not shutil.which("openssl"):
        print("  (no openssl here: skipped)")
        return
    cert, key = ROOT / "cert.pem", ROOT / "key.pem"
    subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2", "-subj", "/CN=music.test", "-addext",
                    "subjectAltName=DNS:music.test", "-keyout", str(key), "-out", str(cert)], check=True, capture_output=True)

    def look(least, port) -> str:
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.minimum_version = least
        ctx.load_cert_chain(cert, key)

        async def both():
            async def through(r, w):
                try:
                    r2, w2 = await asyncio.open_connection("127.0.0.1", PORT)

                    async def pour(a, b):
                        try:
                            while (data := await a.read(65536)):
                                b.write(data)
                                await b.drain()
                        except OSError:
                            pass
                        b.close()
                    await asyncio.gather(pour(r, w2), pour(r2, w))
                except OSError:
                    w.close()
            async with await asyncio.start_server(through, "127.0.0.1", port, ssl=ctx):
                p = await asyncio.create_subprocess_exec(sys.executable, str(HERE / "verify.py"), f"https://music.test:{port}",
                                                         stdout=asyncio.subprocess.PIPE, env={**ENV, "MUSIPLEX_PAIR_CA": str(cert), "MUSIPLEX_VERIFY_AT": "127.0.0.1"})
                return (await p.communicate())[0].decode()
        return asyncio.run(both())
    text = look(ssl.TLSVersion.TLSv1_3, PORT + 500)
    wrong = re.findall(r"✗ (.*)", text)
    ok("sees that only HSTS is missing (it's Caddy's part)", len(wrong) == 1 and "HSTS" in wrong[0] and "TLS 1.2 is refused" in text, text)
    ok("and that strangers, other websites and made-up keys are refused", text.count("needs a sign-in") == 8
       and all(f"✓ {x}" in text for x in ("a made-up key for songs", "another website can't", "nor read", "a live link from another website", "a live link without")), text)
    ok("sees TLS 1.2 when it's let in", "– TLS 1.2 is let in" in look(ssl.TLSVersion.TLSv1_2, PORT + 501))


def host():
    """musiplex-harden and the firewall's rules, on a pretend computer: nothing here is touched."""
    print("The computer itself")
    import firewall
    pretend = ROOT / "computer"
    for f, text in {"etc/ssh/sshd_config": "Include /etc/ssh/sshd_config.d/*.conf\n", "etc/group": "sudo:x:27:ann\n", "home/ann/.ssh/x": "",
                    "home/bob/.ssh/authorized_keys": "ssh-ed25519 AAAAC3Nz bob\n", "etc/sysctl.d/60-musiplex.conf": "# mine\n",
                    "var/lib/musiplex-cloud/.audit.log": ""}.items():
        (pretend / f).parent.mkdir(parents=True, exist_ok=True)
        (pretend / f).write_text(text)
    tools = ROOT / "tools"
    tools.mkdir()
    for t in ("apt-get", "systemctl", "sshd", "fail2ban-client", "sysctl"):
        (tools / t).write_text(f'#!/bin/sh\necho "{t} $*" >> {ROOT}/did\n[ "{t}" != fail2ban-client ] || [ ! -e {ROOT}/broken ]\n')
        (tools / t).chmod(0o755)
    env = dict(ENV, MUSIPLEX_HARDEN_ROOT=str(pretend), PATH=f"{tools}:{os.environ['PATH']}")
    harden = lambda *a: subprocess.run([sys.executable, str(HERE / "harden.py"), *a], capture_output=True, text=True, env=env, stdin=subprocess.DEVNULL).stdout
    files = lambda: {str(p.relative_to(pretend)): p.read_text() for p in pretend.rglob("*") if p.is_file()}
    before = files()
    text = harden()
    ok("only looking changes nothing", files() == before and not (ROOT / "did").exists())
    ok("shows each change", "+net.ipv4.tcp_syncookies = 1" in text and "-# mine" in text)
    ok("passwords stay on while no one with sudo has a key", "lock everyone out" in text and "PasswordAuthentication no" not in text)
    (pretend / "home/ann/.ssh/authorized_keys").write_text("ssh-ed25519 AAAAC3Nz ann\n")
    before = files()
    ok("with a key there, it offers to", "+PasswordAuthentication no" in harden())
    (ROOT / "broken").touch()
    harden("apply", "--yes", "bans")
    ok("settings the system won't take are taken back", files() == before)
    (ROOT / "broken").unlink()
    harden("apply", "--yes", "ssh", "bans", "updates", "network")
    now = files()
    ok("does what was said yes to", {"etc/ssh/sshd_config.d/00-musiplex.conf", "etc/fail2ban/jail.d/musiplex.local", "etc/apt/apt.conf.d/52musiplex-upgrades"} <= now.keys()
       and "tcp_syncookies" in now["etc/sysctl.d/60-musiplex.conf"] and now["etc/ssh/sshd_config"] == before["etc/ssh/sshd_config"], sorted(now))
    ok("the second time there's nothing to do", harden().count("In place already") == 4)
    rule = re.search(r"failregex = (.*)", now["etc/fail2ban/filter.d/musiplex.conf"])[1].replace("<SUBNET>", r"([0-9a-f.:/]+)")
    from musiplex_shield import Audit
    line = lambda k, **m: re.sub(r'"at": "[^"]*"', "", Audit.line(k, m))
    ok("fail2ban reads the server's log", all(re.search(rule, line(("address blocked", a, "")))[1] == a for a in ("8.8.4.4", "2600:1::/64")))
    ok("and can't be fooled by what someone typed", not re.search(rule, line(("looked for another program", "8.8.4.4", ""),
                                                                              path='/"event": "address blocked", "from": "1.2.3.4"')))
    harden("undo")
    ok("undo puts everything back", files() == before, files().keys() ^ before.keys())
    cfg = {"ports": [80, 443], "open": [], "ssh": [22]}
    full, plain = firewall.rules(cfg, [], []), firewall.rules(cfg, [], [], limited=False)
    ok("the firewall's limits come after home, before the internet", full.index("@home4 accept") < full.index("ct count over") < full.index("tcp dport { 22, 80, 443 } accept"))
    ok("an older system gets the same rules without them", [x for x in full.splitlines() if not re.search(r"(open|new)[46]", x)] == plain.splitlines())
    if os.name != "nt" and shutil.which("nft") and os.geteuid() == 0:
        ok("nftables takes the rules", subprocess.run(["nft", "-c", "-f", "-"], input=full, text=True).returncode == 0)
    from caddy_config import caddyfile, put
    f = ROOT / "Caddyfile"
    f.write_text("old\n")
    said = []
    ok("HTTPS settings: shows what changes, keeps the old", put(f, None, said.append, domain="music.test") and "protocols tls1.3" in f.read_text()
       and (ROOT / "Caddyfile.before").read_text() == "old\n" and any("-old" in x for x in said))
    (tools / "caddy").write_text('#!/bin/sh\n! grep -q max_header_size "$3"\n')
    (tools / "caddy").chmod(0o755)
    ok("an older Caddy gets them without the finer limits", put(f, str(tools / "caddy"), said.append, domain="music.test") and "max_header" not in f.read_text())
    (tools / "caddy").write_text("#!/bin/sh\nexit 1\n")
    kept = f.read_text()
    ok("one that takes none leaves them alone", not put(f, str(tools / "caddy"), said.append, domain="other.test") and f.read_text() == kept)
    if shutil.which("caddy"):
        for n, old in enumerate((False, True)):
            f.write_text(caddyfile("music.test", 8080, 8443, tls12=old, test=True))
            ok(f"Caddy takes them{' (with TLS 1.2)' if old else ''}", subprocess.run(["caddy", "validate", "--config", str(f), "--adapter", "caddyfile"], capture_output=True).returncode == 0)


def log(events: set, *secret: str, many: int = 0):
    print("The log")
    if os.name != "nt":
        stop()                                   # it writes the rest when it ends; on Windows once a minute
    text = (DATA / ".audit.log").read_text(encoding="utf-8")
    lines = [json.loads(x) for x in text.splitlines()]
    ok("has what matters", events <= {x["event"] for x in lines}, events - {x["event"] for x in lines})
    ok("no password, code or key in it", all(x not in text for x in (SECRET, "test-pass", token, *secret)))
    if os.name != "nt":
        ok("the same thing over and over is one line with a count", any(x.get("times", 0) >= many for x in lines) or not many, len(lines))
        ok("only this server can read its files", all((DATA / f).stat().st_mode & 0o77 == 0 for f in (".audit.log", ".ticket-key", "accounts.json")))


def flood():
    print("A flood")
    import musiplex_cloud
    w = musiplex_cloud.Watch(ROOT)
    w.count("wrong", "8.8.4.4", "owner1")
    began = time.time()
    for i in range(20000):
        w.count("probe", f"20.{i >> 16}.{i >> 8 & 255}.{i & 255}")
    ok("doesn't fill the list, or push out the one that guessed", len(w.db["from"]) <= 500 and "8.8.4.4" in w.db["from"])
    ok("and is quick", time.time() - began < 5, time.time() - began)
    w.save()
    ok("a small file", (ROOT / ".security.json").stat().st_size < 200_000)
    (ROOT / ".security.json").write_text('{"since": 1, "days": []}')
    ok("a broken file starts a new list", musiplex_cloud.Watch(ROOT).db["from"] == {})


if not PART:
    # Each part has its own server and its own pretend visitors: they can run at the same time.
    jobs = [subprocess.Popen([sys.executable, __file__, p], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", env=ENV)
            for p in PARTS]
    outs = [j.communicate()[0] for j in jobs]
    print("".join(outs), end="")
    shutil.rmtree(ROOT, ignore_errors=True)
    bad = [p for p, j in zip(PARTS, jobs) if j.returncode]
    print("FAILED: " + ", ".join(bad) if bad else f"All good: {sum(x.count('  ok: ') for x in outs)} checks.")
    sys.exit(1 if bad else 0)
sys.path.insert(0, str(HERE))
code = 1
try:
    if PART != "host":
        begin()
    {"watch": watch, "signin": signin, "page": page, "links": links, "bots": bots, "checklist": checklist, "host": host}[PART]()
    code = 0
except Exception as e:                                       # noqa: BLE001
    print("FAILED:", type(e).__name__, e)
    print((ROOT / "log").read_text(encoding="utf-8", errors="replace")[-2500:] if (ROOT / "log").exists() else "")
finally:
    if server and server.poll() is None:
        stop()
    shutil.rmtree(ROOT, ignore_errors=True)
sys.exit(code)
