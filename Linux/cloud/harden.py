#!/usr/bin/env python3
"""Makes the Linux computer a Musiplex server runs on harder to get into (4.4.1). Nothing happens by itself:

    sudo musiplex-harden              what it would do here, with every change to every file. Changes nothing.
    sudo musiplex-harden apply        the same, asking about each part before doing it
    sudo musiplex-harden undo         puts every file back as it was

The parts:
  ssh       signing in from afar only with a key: no passwords, not as root with a password. Left out while
            nobody has a key here, because then nobody could get in.
  bans      fail2ban: an address that keeps failing at SSH, or that Musiplex blocked, can't reach this
            computer at all for a while. Never your home network or Tailscale.
  updates   the system's security updates, by themselves, every day.
  network   the kernel's own protections against forged and flooding traffic.

Every file it writes is its own (named musiplex), next to the system's, whose files stay as they are."""
from __future__ import annotations

import difflib
import json
import os
import pwd
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(os.environ.get("MUSIPLEX_HARDEN_ROOT", "/"))        # tests: a pretend computer
KEPT = ROOT / "var/lib/musiplex-harden/before.json"
HOME = "127.0.0.0/8 ::1 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 169.254.0.0/16 100.64.0.0/10 fc00::/7 fe80::/10"

SSH = """# Musiplex (musiplex-harden): signing in from afar only with a key. To undo: musiplex-harden undo
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
PermitRootLogin prohibit-password
PubkeyAuthentication yes
MaxAuthTries 4
LoginGraceTime 30
MaxStartups 10:30:60
X11Forwarding no
"""

BANS = f"""# Musiplex (musiplex-harden). To undo: musiplex-harden undo
[DEFAULT]
ignoreip = {HOME}
bantime = 1h
bantime.increment = true
bantime.maxtime = 1w
findtime = 15m

[sshd]
enabled = true
backend = systemd
maxretry = 5
"""

BAN_MUSIPLEX = """
# An address that Musiplex itself has blocked (wrong passwords, or looking for other programs' weak spots).
[musiplex]
enabled = true
backend = polling
filter = musiplex
logpath = {log}
port = {ports}
maxretry = 1
"""

FILTER = """# Musiplex (musiplex-harden): reads the server's security log.
[Definition]
datepattern = "at": "%%Y-%%m-%%dT%%H:%%M:%%S%%z"
failregex = ^\\{[^\\w"]*"event": "address blocked", "from": "<SUBNET>"
"""

APT = """// Musiplex (musiplex-harden): security updates by themselves. To undo: musiplex-harden undo
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
"""

SYSCTL = """# Musiplex (musiplex-harden). To undo: musiplex-harden undo
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.rp_filter = 2
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.all.accept_source_route = 0
kernel.kptr_restrict = 1
kernel.dmesg_restrict = 1
"""


def run(*cmd: str, timeout=300) -> subprocess.CompletedProcess:
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL,
                              env=dict(os.environ, DEBIAN_FRONTEND="noninteractive"))
    except (OSError, subprocess.SubprocessError) as e:
        return subprocess.CompletedProcess(cmd, 127, "", str(e))


def read(path: Path) -> str | None:
    try:
        return path.read_text(encoding="utf-8")
    except OSError:
        return None


def package_tool() -> str:
    return next((t for t in ("apt-get", "dnf", "pacman") if shutil.which(t)), "")


def install(name: str) -> bool:
    tool = package_tool()
    cmd = {"apt-get": ["apt-get", "install", "-y", "-qq", name], "dnf": ["dnf", "install", "-y", "-q", name],
           "pacman": ["pacman", "-S", "--needed", "--noconfirm", name]}.get(tool)
    return bool(cmd) and run(*cmd, timeout=900).returncode == 0


def people_with_keys() -> list[str]:
    """Who can sign in with a key and then become root: root itself, or someone in the group that may use sudo."""
    admins = {"root"}
    for line in (read(ROOT / "etc/group") or "").splitlines():
        part = line.split(":")
        if len(part) == 4 and part[0] in ("sudo", "wheel", "admin"):
            admins.update(filter(None, part[3].split(",")))
    try:
        people = pwd.getpwall() if ROOT == Path("/") else []
    except OSError:
        people = []
    homes = {p.pw_name: Path(p.pw_dir) for p in people}
    if ROOT != Path("/"):
        homes = {"root": ROOT / "root", **{d.name: d for d in (ROOT / "home").glob("*")}}
    found = []
    for name in sorted(admins & homes.keys()):
        text = "\n".join(read(homes[name] / ".ssh" / f) or "" for f in ("authorized_keys", "authorized_keys2"))
        if re.search(r"(?m)^[^#\n]*\b(ssh-(ed25519|rsa)|ecdsa-sha2-\S+|sk-\S+@openssh\.com) AAAA", text):
            found.append(name)
    return found


def musiplex_log() -> Path | None:
    return next((p for d in ("var/lib/musiplex-cloud", "var/lib/musiplex-online") if (p := ROOT / d / ".audit.log").exists()), None)


def web_ports() -> str:
    try:
        ports = json.loads(read(ROOT / "etc/musiplex-online/firewall.json") or "{}").get("ports") or [80, 443]
    except ValueError:
        ports = [80, 443]
    return ",".join(str(int(p)) for p in ports)


def parts() -> list[dict]:
    """What fits this computer: each with its files, how to use them, and why it's left out if it is."""
    out = []
    keys = people_with_keys()
    include = re.search(r"(?mi)^\s*Include\s+\S*sshd_config\.d", read(ROOT / "etc/ssh/sshd_config") or "")
    ssh = {"name": "ssh", "what": "Remote sign-in (SSH) only with a key: no passwords, and root only with a key.",
           "files": {ROOT / "etc/ssh/sshd_config.d/00-musiplex.conf": SSH}, "check": ["sshd", "-t"],
           "use": [["systemctl", "reload", "ssh"], ["systemctl", "reload", "sshd"]]}
    if not (ROOT / "etc/ssh/sshd_config").exists():
        ssh["skip"] = "SSH isn't installed here."
    elif not include:
        ssh["skip"] = "This computer's sshd_config doesn't read sshd_config.d, so it isn't changed."
    elif not keys:
        ssh["skip"] = ("Nobody who can use sudo has a key here yet, so turning passwords off would lock everyone out. From your own\n"
                       "      computer:  ssh-copy-id YOU@THIS-SERVER   then run this again.")
    else:
        ssh["what"] += f" (Has a key: {', '.join(keys)}. Whoever signs in with a password now, can't afterwards.)"
    out.append(ssh)

    log = musiplex_log()
    files = {ROOT / "etc/fail2ban/jail.d/musiplex.local": BANS}
    if log:
        files = {ROOT / "etc/fail2ban/filter.d/musiplex.conf": FILTER,
                 ROOT / "etc/fail2ban/jail.d/musiplex.local": BANS + BAN_MUSIPLEX.format(log="/" + str(log.relative_to(ROOT)), ports=web_ports())}
    out.append({"name": "bans", "what": "fail2ban: whoever keeps failing at SSH" + (" or was blocked by Musiplex" if log else "") +
                " can't reach this computer for an hour, longer each time.", "files": files, "install": "fail2ban",
                "check": ["fail2ban-client", "-t"], "use": [["systemctl", "enable", "fail2ban"], ["systemctl", "restart", "fail2ban"]]})

    tool = package_tool()
    if tool == "apt-get":
        out.append({"name": "updates", "what": "Security updates by themselves, every day.", "install": "unattended-upgrades",
                    "files": {ROOT / "etc/apt/apt.conf.d/52musiplex-upgrades": APT}, "use": [["systemctl", "enable", "--now", "apt-daily-upgrade.timer"]]})
    elif tool == "dnf":
        out.append({"name": "updates", "what": "Security updates by themselves, every day (dnf-automatic).", "install": "dnf-automatic",
                    "files": {ROOT / "etc/systemd/system/dnf-automatic-install.service.d/musiplex.conf":
                              "# Musiplex (musiplex-harden)\n[Service]\nExecStart=\nExecStart=/usr/bin/dnf -y --security upgrade\n"},
                    "use": [["systemctl", "daemon-reload"], ["systemctl", "enable", "--now", "dnf-automatic-install.timer"]]})
    else:
        out.append({"name": "updates", "what": "Security updates by themselves.", "files": {},
                    "skip": "Not on this system: Arch wants its updates looked at. Run  sudo pacman -Syu  every week or so."})
    out.append({"name": "network", "what": "The kernel's own protections against forged and flooding traffic.",
                "files": {ROOT / "etc/sysctl.d/60-musiplex.conf": SYSCTL}, "use": [["sysctl", "-q", "-p", "/etc/sysctl.d/60-musiplex.conf"]]})
    return out


def differences(part: dict) -> list[str]:
    lines = []
    for path, text in part["files"].items():
        old = read(path)
        if old != text:
            lines += difflib.unified_diff((old or "").splitlines(), text.splitlines(), str(path) if old is not None else "(no such file)",
                                          str(path), lineterm="", n=1)
    return lines


def put_back(path: str, old: str | None):
    if old is None:
        Path(path).unlink(missing_ok=True)
    else:
        Path(path).write_text(old, encoding="utf-8")


def do(part: dict) -> str | None:
    """Writes a part's files and uses them. Anything wrong: every file as it was, and what went wrong."""
    if part.get("install") and not install(part["install"]):
        return f"Couldn't install {part['install']}."
    kept = json.loads(read(KEPT) or "{}")
    before = {str(p): read(p) for p in part["files"]}
    for path, text in part["files"].items():
        kept.setdefault(str(path), before[str(path)])           # as it was before Musiplex ever changed it
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        os.chmod(path, 0o644)
    if part.get("check") and (got := run(*part["check"])).returncode:
        for path, old in before.items():
            put_back(path, old)
        return "The system didn't accept it, so everything is as it was: " + ((got.stderr or got.stdout).strip().splitlines() or ["?"])[-1][:200]
    KEPT.parent.mkdir(parents=True, exist_ok=True)
    KEPT.write_text(json.dumps(kept, indent=1), encoding="utf-8")
    os.chmod(KEPT, 0o600)
    for cmd in part.get("use", []):
        run(*cmd)
    return None


def undo():
    kept = json.loads(read(KEPT) or "{}")
    if not kept:
        print("There's nothing to undo.")
        return
    for path, old in kept.items():
        print("  " + ("back as it was: " if old is not None else "taken away: ") + path)
        put_back(path, old)
    KEPT.unlink()
    for cmd in (["systemctl", "reload", "ssh"], ["systemctl", "reload", "sshd"], ["systemctl", "restart", "fail2ban"], ["systemctl", "daemon-reload"]):
        run(*cmd)
    print("Undone. (fail2ban and the update tool stay installed. The kernel's settings go back at the next restart.)")


def docker_ports():
    """Ports that Docker opened to everyone go around the firewall: only said, never changed."""
    if not shutil.which("docker"):
        return
    rows = [r for r in run("docker", "ps", "--format", "{{.Names}}\t{{.Ports}}").stdout.splitlines() if re.search(r"(0\.0\.0\.0|\[::\]):\d+->", r)]
    if rows:
        print("\nLook at this yourself: Docker opens these to the whole internet, around the firewall. In each one's settings, put\n"
              "127.0.0.1: before the port (ports: \"127.0.0.1:5432:5432\") unless it's meant for everyone:")
        for r in rows:
            print("  " + r.replace("\t", "  "))


def main(args: list[str]) -> int:
    what = args[0] if args else "show"
    if what not in ("show", "apply", "undo"):
        print("musiplex-harden | musiplex-harden apply [--yes PART…] | musiplex-harden undo", file=sys.stderr)
        return 1
    if ROOT == Path("/") and os.geteuid() != 0:
        print("Run it with sudo.", file=sys.stderr)
        return 1
    if what == "undo":
        undo()
        return 0
    chosen, bad = (args[2:] if args[1:2] == ["--yes"] else None), 0
    if what == "show":
        print("Nothing is changed. This is what  sudo musiplex-harden apply  would do here, asking about each part:")
    for part in parts():
        print(f"\n== {part['name']}: {part['what']}")
        if part.get("skip"):
            print("   Left out: " + part["skip"])
            continue
        diff = differences(part)
        if not diff:
            print("   In place already.")
            continue
        if part.get("install"):
            print(f"   Installs: {part['install']}")
        print("\n".join("   " + line for line in diff))
        if what == "show":
            continue
        if chosen is not None:
            yes = part["name"] in chosen
        else:
            yes = input(f"   Do this ({part['name']})? [y/N] ").strip().lower() in ("y", "yes")
        if not yes:
            print("   Skipped.")
            continue
        problem = do(part)
        print("   " + (problem or "Done." + (" Before you close this window, check in a second one that you can still sign in." if part["name"] == "ssh" else "")))
        bad += bool(problem)
    docker_ports()
    if what == "show":
        print("\nRemote sign-in only over Tailscale, not from the internet at all:  sudo musiplex-firewall ssh off")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
