#!/usr/bin/python3 -I
# Musiplex Focus blocker for Linux
# version 1
"""Blocks the websites and IP addresses on your Focus list while Focus is on.

Installed once with your password (Musiplex → Focus → Turn on website blocking), as root in
/usr/local/lib/musiplex. systemd starts it when Musiplex changes the list; it stops by itself
when Focus is off, so nothing runs the rest of the time.

- Websites: /etc/hosts (the name, www. and other common ones), and the firewall on the
  addresses they resolve to (connections already open, and browsers that look names up
  themselves).
- IP addresses: the firewall (nftables, or iptables where there's no nft).

Everything read from the list is checked before use. `--remove` takes it all out again.
"""

import ipaddress
import os
import random
import re
import shutil
import socket
import struct
import subprocess
import sys
import time

HOME = "/usr/local/lib/musiplex"
SCRIPT = HOME + "/focus_blocker.py"
WHERE = HOME + "/focus-list-path"          # which file to read (written at install)
UNITS = "/etc/systemd/system"
HOSTS = "/etc/hosts"
BEGIN, END = "# >>> Musiplex Focus", "# <<< Musiplex Focus"
TABLE = "musiplex_focus"
CHAIN = "MUSIPLEX_FOCUS"
COMMON = ("", "www.", "m.", "mobile.", "app.", "web.", "old.", "new.", "music.", "api.")
DOMAIN = re.compile(r"[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)+")


def read_list(path):
    """(on, domains, ips); off when the file isn't there."""
    on, domains, ips = False, [], []
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f.read(200_000).splitlines():
                if line == "on":
                    on = True
                elif line.startswith("domain "):
                    d = line[7:]
                    if len(d) <= 253 and DOMAIN.fullmatch(d):
                        domains.append(d)
                elif line.startswith("ip "):
                    try:
                        net = ipaddress.ip_network(line[3:], strict=False)
                    except ValueError:
                        continue
                    if net.prefixlen:            # never "everything"
                        ips.append(str(net))
    except OSError:
        return False, [], []
    return (True, domains, ips) if on else (False, [], [])


def hosts_text(old, domains):
    """The hosts file with our part replaced (or taken out)."""
    out, skip = [], False
    for line in old.splitlines():
        if line == BEGIN:
            skip = True
        elif line == END:
            skip = False
        elif not skip:
            out.append(line)
    if domains:
        out.append(BEGIN)
        for d in domains:
            names = " ".join(p + d for p in COMMON)
            out += [f"0.0.0.0 {names}", f":: {names}"]
        out.append(END)
    return "\n".join(out) + "\n"


def write_hosts(domains):
    with open(HOSTS, encoding="utf-8", errors="surrogateescape") as f:
        old = f.read()
    new = hosts_text(old, domains)
    if new != old:
        with open(HOSTS, "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write(new)


# ---- looking names up, straight from the network's DNS server (the system's own answer is blocked)

def dns_servers():
    out = []
    for path in ("/run/systemd/resolve/resolv.conf", "/run/NetworkManager/no-stub-resolv.conf", "/etc/resolv.conf"):
        try:
            with open(path) as f:
                for line in f:
                    w = line.split()
                    if len(w) > 1 and w[0] == "nameserver" and not w[1].startswith("127.") and w[1] not in out:
                        out.append(w[1])
        except OSError:
            pass
    return out[:3]


def build_query(name, kind, ident):
    q = struct.pack(">HHHHHH", ident, 0x0100, 1, 0, 0, 0)
    for part in name.split("."):
        q += bytes([len(part)]) + part.encode()
    return q + b"\0" + struct.pack(">HH", kind, 1)


def read_answer(data, ident):
    """The addresses in a DNS answer."""
    out = []
    if len(data) < 12 or struct.unpack(">H", data[:2])[0] != ident:
        return out
    questions, answers = struct.unpack(">HH", data[4:8])

    def skip(i):
        while data[i]:
            if data[i] & 0xC0:
                return i + 2
            i += data[i] + 1
        return i + 1
    try:
        i = 12
        for _ in range(questions):
            i = skip(i) + 4
        for _ in range(answers):
            i = skip(i)
            kind, _, _, size = struct.unpack(">HHIH", data[i:i + 10])
            i += 10
            if kind == 1 and size == 4:
                out.append(socket.inet_ntop(socket.AF_INET, data[i:i + 4]))
            elif kind == 28 and size == 16:
                out.append(socket.inet_ntop(socket.AF_INET6, data[i:i + 16]))
            i += size
    except (IndexError, struct.error):
        pass
    return out


def public(ip):
    """Only addresses on the internet: a wrong DNS answer must never block your own network."""
    a = ipaddress.ip_address(ip)
    return a.is_global and not a.is_multicast


def resolve(domains):
    servers, found, until = dns_servers(), set(), time.monotonic() + 20   # offline: don't hang about
    for d in domains:
        if time.monotonic() > until:
            break
        for name in (d, "www." + d):
            if any(len(p) > 63 or not p for p in name.split(".")):
                continue
            for kind in (1, 28):
                for server in servers:
                    ident = random.SystemRandom().randrange(65536)
                    try:
                        with socket.socket(socket.AF_INET6 if ":" in server else socket.AF_INET, socket.SOCK_DGRAM) as s:
                            s.settimeout(1.5)
                            s.connect((server, 53))
                            s.send(build_query(name, kind, ident))
                            found.update(ip for ip in read_answer(s.recv(4096), ident) if public(ip))
                        break
                    except OSError:
                        continue
    return found


# ---- firewall

def split(addresses):
    nets = [ipaddress.ip_network(a, strict=False) for a in addresses]
    return (sorted(str(n) for n in ipaddress.collapse_addresses(n for n in nets if n.version == 4)),
            sorted(str(n) for n in ipaddress.collapse_addresses(n for n in nets if n.version == 6)))


def nft_text(addresses):
    """Our own table, replaced in one step; nothing else in the firewall is touched."""
    v4, v6 = split(addresses)
    out = [f"table inet {TABLE}", f"delete table inet {TABLE}"]
    if v4 or v6:
        out.append(f"table inet {TABLE} {{")
        if v4:
            out.append(f"  set v4 {{ type ipv4_addr; flags interval; elements = {{ {', '.join(v4)} }} }}")
        if v6:
            out.append(f"  set v6 {{ type ipv6_addr; flags interval; elements = {{ {', '.join(v6)} }} }}")
        out.append("  chain out { type filter hook output priority -5; policy accept;")
        if v4:
            out.append("    ip daddr @v4 reject")
        if v6:
            out.append("    ip6 daddr @v6 reject")
        out += ["  }", "}"]
    return "\n".join(out) + "\n"


def run(cmd, text=None):
    try:
        r = subprocess.run(cmd, input=text, text=True, capture_output=True, timeout=30)
        if r.returncode and text:
            print(" ".join(cmd), "failed:", r.stderr.strip()[:500], flush=True)
        return r.returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def write_firewall(addresses):
    if shutil.which("nft"):
        return run(["nft", "-f", "-"], nft_text(addresses))
    ok = True
    for tool, list_ in zip(("iptables", "ip6tables"), split(addresses)):
        if not shutil.which(tool):
            ok = False
            continue
        while run([tool, "-w", "-D", "OUTPUT", "-j", CHAIN]):
            pass
        run([tool, "-w", "-F", CHAIN])
        run([tool, "-w", "-X", CHAIN])
        if list_:
            run([tool, "-w", "-N", CHAIN])
            for a in list_:
                ok = run([tool, "-w", "-A", CHAIN, "-d", a, "-j", "REJECT"]) and ok
            run([tool, "-w", "-I", "OUTPUT", "-j", CHAIN])
    return ok


def flush_dns():
    for cmd in (["resolvectl", "flush-caches"], ["nscd", "-i", "hosts"]):
        if shutil.which(cmd[0]):
            run(cmd)


def clean():
    write_hosts([])
    write_firewall([])
    flush_dns()


# ---- running

def block(path):
    """Until Focus is off: apply the list, put it back if it's taken out, and look the
    websites up again every 5 minutes (they move), keeping the old addresses."""
    last, last_fw, found, looked = None, None, set(), 0.0
    while True:
        on, domains, ips = read_list(path)
        if not on:
            clean()
            if not read_list(path)[0]:
                return
            last = last_fw = None
            continue
        write_hosts(domains)
        if domains != last or time.monotonic() - looked > 300:
            if domains != last:
                flush_dns()
                write_firewall(sorted(set(ips) | found))      # what's known already, while looking
            fresh = resolve(domains)
            found = fresh if domains != last else found | fresh
            last, last_fw, looked = domains, None, time.monotonic()
        fw = sorted(set(ips) | found)
        if fw != last_fw:
            write_firewall(fw)
            last_fw = fw
        time.sleep(2)


SERVICE = f"""[Unit]
Description=Musiplex Focus website blocker (runs only while Focus is on)
StartLimitIntervalSec=0

[Service]
ExecStart=/usr/bin/python3 -I {SCRIPT}
Restart=on-failure
RestartSec=5
MemoryMax=80M

[Install]
WantedBy=multi-user.target
"""


def install(path):
    if not os.path.isabs(path) or re.search(r"[\x00-\x1f]", path) or not path.endswith("focus-block.txt"):
        raise SystemExit("That isn't a Musiplex Focus list.")
    os.makedirs(HOME, mode=0o755, exist_ok=True)
    with open(os.path.abspath(__file__), encoding="utf-8") as f:
        me = f.read()
    for target, text, mode in (
            (SCRIPT, me, 0o755), (WHERE, path + "\n", 0o644),
            (f"{UNITS}/musiplex-focus.service", SERVICE, 0o644),
            (f"{UNITS}/musiplex-focus.path",
             "[Unit]\nDescription=Starts the Musiplex Focus blocker when the list changes\n\n[Path]\n"
             f"PathChanged={path.replace('%', '%%')}\nUnit=musiplex-focus.service\n\n[Install]\nWantedBy=multi-user.target\n", 0o644)):
        with open(target + ".new", "w", encoding="utf-8") as f:
            f.write(text)
        os.chmod(target + ".new", mode)
        os.chown(target + ".new", 0, 0)
        os.replace(target + ".new", target)
    for cmd in (["daemon-reload"], ["enable", "--now", "musiplex-focus.path"], ["enable", "musiplex-focus.service"],
                ["restart", "musiplex-focus.service"]):
        r = subprocess.run(["systemctl", *cmd], capture_output=True, text=True)
        if r.returncode:
            raise SystemExit(r.stderr.strip() or "systemd refused it")


def remove():
    subprocess.run(["systemctl", "disable", "--now", "musiplex-focus.path", "musiplex-focus.service"], capture_output=True)
    clean()
    for f in (SCRIPT, WHERE, f"{UNITS}/musiplex-focus.service", f"{UNITS}/musiplex-focus.path"):
        if os.path.exists(f):
            os.remove(f)
    if os.path.isdir(HOME) and not os.listdir(HOME):
        os.rmdir(HOME)
    subprocess.run(["systemctl", "daemon-reload"], capture_output=True)


def main():
    if os.geteuid() != 0:
        raise SystemExit("This needs to run as root.")
    if sys.argv[1:2] == ["--install"] and len(sys.argv) == 3:
        install(sys.argv[2])
    elif sys.argv[1:] == ["--remove"]:
        remove()
    else:
        with open(WHERE, encoding="utf-8") as f:
            block(f.read().rstrip("\n"))


if __name__ == "__main__":
    main()
