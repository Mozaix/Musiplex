#!/usr/bin/env python3
"""Musiplex's guard for a Linux server (4.1): from the internet, only the ports Musiplex uses can be
reached. Every other program on the computer is blocked from outside, over IPv4 and IPv6.

Your home network isn't touched (private addresses, and this home's own IPv6 network), nor is
Tailscale, nor anything this computer connects to itself. It's a table of its own (nftables), so any
firewall already here (ufw, firewalld) keeps its rules and works alongside it. Docker's published
ports pass another way and aren't covered.

    musiplex-firewall status | on | off | open PORT | close PORT | ssh off | ssh keep | ssh on

`open` lets one more port in from the internet (a game server, say); `close` takes it back.
Remote sign-in (SSH) stays open where it's needed from outside: on a rented server (one with its own
internet address), and where someone has signed in from the internet lately. `ssh off` closes it to the internet
all the same (4.4.1): only while signed in over Tailscale, and it opens again unless you confirm. Runs as root, from
musiplex-firewall.service and its timer; needs only Python itself."""

from __future__ import annotations

import ipaddress
import json
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

CONFIG = Path(os.environ.get("MUSIPLEX_FIREWALL_CONFIG", "/etc/musiplex-online/firewall.json"))
STATUS = Path(os.environ.get("MUSIPLEX_FIREWALL_STATUS", "/run/musiplex-firewall.json"))
IF_INET6 = Path("/proc/net/if_inet6")
TABLE = "musiplex_guard"
HOME4 = ["0.0.0.0/32", "10.0.0.0/8", "127.0.0.0/8", "169.254.0.0/16", "172.16.0.0/12", "192.168.0.0/16"]
HOME6 = ["::1/128", "fc00::/7", "fe80::/10"]
SHARED = ipaddress.ip_network("100.64.0.0/10")        # Tailscale, and homes behind a provider's shared address


def run(*cmd: str, stdin: str | None = None) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(cmd, input=stdin, capture_output=True, text=True, timeout=20)
    except (OSError, subprocess.SubprocessError) as e:
        return subprocess.CompletedProcess(cmd, 127, "", str(e))


def load() -> dict:
    try:
        got = json.loads(CONFIG.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        got = {}
    got = got if isinstance(got, dict) else {}
    clean = lambda k: sorted({p for p in got.get(k) or [] if isinstance(p, int) and 0 < p < 65536})
    return {"on": got.get("on", True) is not False, "ports": clean("ports"), "open": clean("open"),
            "ssh": clean("ssh"), "tailscale": got.get("tailscale") is True,
            "ssh_off": got.get("ssh_off") is True, "ssh_back": float(got.get("ssh_back") or 0)}


def write(path: Path, data: dict, mode: int):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=1), encoding="utf-8")
    os.chmod(tmp, mode)
    tmp.replace(path)


def from_internet(address: str) -> bool:
    """Is this an address out on the internet, rather than one in a home (or Tailscale)?"""
    try:
        ip = ipaddress.ip_address(address.strip("[]").split("%")[0])
    except ValueError:
        return False
    if getattr(ip, "ipv4_mapped", None):
        ip = ip.ipv4_mapped
    if ip.version == 4:
        return ip not in SHARED and not ip.is_multicast and not any(ip in ipaddress.ip_network(n) for n in HOME4)
    return not ip.is_multicast and not any(ip in ipaddress.ip_network(n) for n in HOME6)


def rented() -> bool:
    """Has this computer an internet IPv4 address of its own (a rented server), with no router in front?"""
    out = run("ip", "-4", "-o", "addr", "show", "scope", "global").stdout
    return any(from_internet(a) for a in re.findall(r"\binet (\d+\.\d+\.\d+\.\d+)", out))


def home_ipv6() -> list[str]:
    """This home's own IPv6 network (the provider gives it, and may change it)."""
    found = set()
    try:
        lines = IF_INET6.read_text().splitlines()
    except OSError:
        return []
    for line in lines:
        part = line.split()
        if len(part) < 6 or part[3] != "00" or part[5] == "lo":         # 00: a full internet address
            continue
        bits = int(part[2], 16)
        if 48 <= bits <= 64:
            net = ipaddress.ip_network((int(part[0], 16), bits), strict=False)
        else:                                                              # a single address: its usual /64
            net = ipaddress.ip_network((int(part[0], 16), 64), strict=False)
        if not net.subnet_of(ipaddress.ip_network("fc00::/7")):
            found.add(str(net))
    return sorted(found)


def ssh_ports() -> list[int]:
    ports = {22}
    ports.update(int(p) for p in re.findall(r"(?m)^port (\d+)$", run("sshd", "-T").stdout))
    ports.update(int(p) for p in re.findall(r"ListenStream=.*?(\d+)\s*$|Listen=.*?:(\d+) ",
                                            run("systemctl", "show", "ssh.socket", "sshd.socket", "-p", "Listen").stdout)
                 for p in p if p)
    return sorted(p for p in ports if 0 < p < 65536)


def ssh_from_internet(ports: list[int]) -> bool:
    """Is someone signed in over SSH from the internet now, or were they lately?"""
    for line in run("ss", "-Htn", "state", "established").stdout.splitlines():
        part = line.split()
        if len(part) >= 4 and part[-2].rsplit(":", 1)[-1].isdigit() and int(part[-2].rsplit(":", 1)[-1]) in ports \
                and from_internet(part[-1].rsplit(":", 1)[0]):
            return True
    for line in run("last", "-i", "-n", "300").stdout.splitlines():
        part = line.split()
        if len(part) > 2 and part[1].startswith("pts") and from_internet(part[2]):
            return True
    journal = run("journalctl", "-q", "--no-pager", "-o", "cat", "-t", "sshd", "-t", "sshd-session", "--since", "-60days", "-n", "20000").stdout
    if any(from_internet(a) for a in re.findall(r"Accepted \S+ for \S+ from (\S+) port", journal)):
        return True
    return False


def on_tailscale() -> bool:
    """Is whoever runs this signed in over Tailscale? (sudo forgets where from, but not which process.)"""
    if not run("ip", "-o", "link", "show", "tailscale0").stdout.strip():
        return False
    pid = os.getpid()
    for _ in range(12):
        try:
            env = Path(f"/proc/{pid}/environ").read_bytes().split(b"\0")
            pid = int(re.search(r"(?m)^PPid:\s*(\d+)", Path(f"/proc/{pid}/status").read_text())[1])
        except (OSError, TypeError, ValueError):
            return False
        for e in env:
            if e.startswith(b"SSH_CONNECTION="):
                try:
                    a = ipaddress.ip_address(e[15:].split()[0].decode())
                except (ValueError, IndexError):
                    return False
                return a in SHARED if a.version == 4 else a in ipaddress.ip_network("fd7a:115c:a1e0::/48")
        if pid <= 1:
            return False
    return False


def vpn_ports() -> list[int]:
    """A WireGuard VPN on this computer has to be reachable to be of use."""
    out = run("wg", "show", "all", "listen-port").stdout if shutil.which("wg") else ""
    return sorted({int(line.split()[-1]) for line in out.splitlines() if line.split() and line.split()[-1].isdigit()} - {0})


# From one place on the internet (4.4.1): this many connections open at once, and this many new ones a second
# after a burst. A home full of devices needs a few; a flood would use up every one the server has.
OPEN, NEW, BURST = 200, 25, 150


def limits(ports: str) -> tuple[list[str], list[str]]:
    """The lists the firewall keeps by itself, and the rules that use them. (IPv6: by network, one home has a whole /64.)"""
    sets, use = [], []
    for v, kind, who in (("4", "ipv4_addr", "ip saddr"), ("6", "ipv6_addr", "ip6 saddr and ffff:ffff:ffff:ffff::")):
        sets += [f"\tset open{v} {{ type {kind}; size 65535; flags dynamic; }}",
                 f"\tset new{v} {{ type {kind}; size 65535; flags dynamic,timeout; timeout 1m; }}"]
        use += [f"\t\ttcp dport {{ {ports} }} ct state new add @open{v} {{ {who} ct count over {OPEN} }} counter drop",
                f"\t\ttcp dport {{ {ports} }} ct state new update @new{v} {{ {who} limit rate over {NEW}/second burst {BURST} packets }} counter drop"]
    return sets, use


def rules(cfg: dict, home6: list[str], vpn: list[int], limited: bool = True) -> str:
    tcp = sorted({*cfg["ports"], *cfg["open"], *cfg["ssh"]})
    udp = sorted({*cfg["open"], *vpn})
    nets = lambda items: ", ".join(items)
    ports = lambda items: ", ".join(map(str, items))
    sets, use = limits(ports(cfg["ports"])) if limited and cfg["ports"] else ([], [])
    v6 = [str(n) for n in ipaddress.collapse_addresses(ipaddress.ip_network(n) for n in [*HOME6, *home6])]
    return "\n".join([
        f"table inet {TABLE} {{",
        f"\tset home4 {{ type ipv4_addr; flags interval; elements = {{ {nets(HOME4)} }}; }}",
        f"\tset home6 {{ type ipv6_addr; flags interval; elements = {{ {nets(v6)} }}; }}",
        *sets,
        "\tchain incoming {",
        "\t\ttype filter hook input priority -5; policy accept;",
        "\t\tct state established,related accept",
        "\t\tmeta l4proto != { tcp, udp } accept",             # ping, and what IPv6 itself needs
        '\t\tiifname "lo" accept',
        '\t\tiifname "tailscale0" accept',
        "\t\tip saddr @home4 accept",
        "\t\tip6 saddr @home6 accept",
        *use,
        *([f"\t\ttcp dport {{ {ports(tcp)} }} accept"] if tcp else []),
        *([f"\t\tudp dport {{ {ports(udp)} }} accept"] if udp else []),
        "\t\tcounter drop",
        "\t}", "}", ""])


def blocked() -> int | None:
    """How many tries it has stopped (None: the guard isn't in place)."""
    got = run("nft", "list", "chain", "inet", TABLE, "incoming")
    if got.returncode:
        return None
    return sum(map(int, re.findall(r"counter packets (\d+)", got.stdout)))


def remove():
    if blocked() is not None:
        run("nft", "delete", "table", "inet", TABLE)


def apply() -> dict:
    cfg = load()
    try:
        before = json.loads(STATUS.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        before = {}
    status = {"on": cfg["on"], "ports": cfg["ports"], "open": cfg["open"], "ssh": [], "problem": None, "blocked": 0}
    if not cfg["on"]:
        remove()
    elif not cfg["ports"] and not cfg["tailscale"]:
        status["problem"] = "The setup hasn't said which ports Musiplex uses."
    elif not shutil.which("nft"):
        status["problem"] = "nftables isn't installed on this computer."
    else:
        direct = rented()
        if cfg["ssh_off"] and 0 < cfg["ssh_back"] < time.time():       # nobody said it still works: open again
            cfg.update(ssh_off=False, ssh_back=0.0)
            write(CONFIG, cfg, 0o600)
        if cfg["ssh_off"]:
            cfg["ssh"] = []                                              # (not saved: `ssh on` finds them again)
        elif not cfg["ssh"]:
            ports = ssh_ports()
            if direct or ssh_from_internet(ports):       # never lock out someone who works on it from afar
                cfg["ssh"] = ports
                write(CONFIG, cfg, 0o600)
        status["ssh"] = cfg["ssh"]
        how = (cfg, [] if direct else home_ipv6(), vpn_ports())
        text = rules(*how)
        count = blocked()
        if count is None or before.get("rules") != text:          # new, changed, or another tool cleared it
            # Added and removed first so that it's there to remove: the change happens in one step.
            for limited in (True, False):             # an older system may not know the limits: then without them
                got = run("nft", "-f", "-", stdin=f"add table inet {TABLE}\ndelete table inet {TABLE}\n{rules(*how, limited=limited)}")
                if not got.returncode:
                    break
            status["limits"] = limited and bool(cfg["ports"])
            if got.returncode:
                status["problem"] = "This computer's firewall didn't take the rules: " + (got.stderr.strip().splitlines() or ["unknown error"])[0][:200]
            status["earlier"] = (before.get("earlier") or 0) + (count if count is not None else before.get("now") or 0)
            count = 0
        else:
            status["earlier"] = before.get("earlier") or 0
            status["limits"] = before.get("limits", False)
        status["now"] = count
        status["blocked"] = status["earlier"] + count
        status["rules"] = "" if status["problem"] else text
    status["active"] = cfg["on"] and not status["problem"]
    status["at"] = time.time()
    write(STATUS, status, 0o644)
    return status


def words(s: dict) -> str:
    if not s["on"]:
        return "The guard is off: any program on this computer can be reached from the internet if your router lets it."
    if s["problem"]:
        return "The guard isn't working: " + s["problem"]
    names = lambda ports: ", ".join(map(str, ports))
    return "\n".join(filter(None, [
        f"The guard is on. From the internet, only Musiplex's ports can be reached: {names(s['ports'])}." if s["ports"] else
        "The guard is on. From the internet, nothing here can be reached: Musiplex uses Tailscale.",
        f"Also open, because you opened them: {names(s['open'])}." if s["open"] else "",
        f"Remote sign-in (SSH) stays open: {names(s['ssh'])}." if s["ssh"] else "",
        f"One address may have {OPEN} connections open, and make {NEW} new ones a second." if s.get("limits") else "",
        f"Tries blocked: {s['blocked']}."]))


def main(args: list[str]) -> int:
    what = args[0] if args else "status"
    if os.geteuid() != 0:
        print("Run it with sudo.", file=sys.stderr)
        return 1
    cfg = load()
    if what == "setup":                                    # from the setup: the ports Musiplex uses here
        cfg["ports"] = sorted({int(p) for p in args[1:] if p.isdigit() and 0 < int(p) < 65536})
        cfg["tailscale"] = "tailscale" in args[1:]          # then it needs none (4.4)
        if "ssh" in args[1:]:
            cfg["ssh"] = ssh_ports()
        write(CONFIG, cfg, 0o600)
    elif what in ("on", "off"):
        cfg["on"] = what == "on"
        write(CONFIG, cfg, 0o600)
    elif what in ("open", "close"):
        if len(args) != 2 or not re.fullmatch(r"\d{1,5}", args[1]) or not 0 < int(args[1]) < 65536:
            print("Give a port number, like 25565.", file=sys.stderr)
            return 1
        port = int(args[1])
        if what == "close" and port in cfg["ports"]:
            print(f"Musiplex itself uses port {port}.", file=sys.stderr)
            return 1
        cfg["open"] = sorted({*cfg["open"], port}) if what == "open" else [p for p in cfg["open"] if p != port]
        write(CONFIG, cfg, 0o600)
    elif what == "ssh" and args[1:] in (["off"], ["keep"], ["on"]):
        if args[1] == "off":
            if not on_tailscale():
                print("Do this while signed in over Tailscale (ssh to this computer's 100.x address), so it's certain that way in\n"
                      "works. Nothing was changed.", file=sys.stderr)
                return 1
            cfg.update(ssh_off=True, ssh_back=time.time() + 600)
            print("Remote sign-in from the internet closes now. If all's well, run within 10 minutes:  musiplex-firewall ssh keep\n"
                  "Otherwise it opens again by itself (within 5 minutes after that).")
        elif args[1] == "keep":
            cfg["ssh_back"] = 0.0
        else:
            cfg.update(ssh_off=False, ssh_back=0.0)
        write(CONFIG, cfg, 0o600)
    elif what == "remove":
        remove()
        return 0
    elif what not in ("status", "apply"):
        print("musiplex-firewall status | on | off | open PORT | close PORT | ssh off | ssh keep | ssh on", file=sys.stderr)
        return 1
    status = apply()
    print(words(status))
    return 1 if status["problem"] else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
