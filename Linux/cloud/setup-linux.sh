#!/usr/bin/env bash
# Musiplex Online on a Linux computer at home (a spare PC, laptop or Raspberry Pi that stays on):
# the same kind of server as an Android device at home (ANDROID.md), as a background service.
# Made for Debian, Ubuntu, Linux Mint, Raspberry Pi OS, Arch, CachyOS, Manjaro, EndeavourOS and
# Fedora. The Musiplex-…-Linux-Server.run
# download runs this for you; from a copy of the repo:  sudo bash Linux/cloud/setup-linux.sh
#
# It asks whether this is your first Musiplex server or a backup for it: a backup keeps a copy of
# everything and takes over by itself when the first one is off (musiplex_pair.py).
# Run it again at any time to update Musiplex; your accounts, songs and settings stay.
#
# The Musiplex Server app (server_app.py) runs it for you with its answers in a file:
#   setup-linux.sh --answers FILE     (lines of key=value: role, sub, token, owner, password, email,
#                                      code, outside, awake, net; nothing is asked in a terminal)
set -euo pipefail

say() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
die() { printf '\n\033[31m%s\033[0m\n' "$*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || die "Run it with sudo:  sudo bash $0"
# The Musiplex Server app runs this through the computer's password box (pkexec), which gives it a
# short PATH without /usr/local/bin, where the musiplex-cloud command goes.
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin${PATH:+:$PATH}"
declare -A answer=()
if [[ "${1:-}" = --answers ]]; then
  [[ -f "${2:-}" ]] || die "No answers file."
  while IFS='=' read -r k v || [[ -n "$k" ]]; do [[ -n "$k" ]] && answer[$k]="$v"; done < "$2"
  answers=1
else
  answers=""
fi
# ask VAR KEY PROMPT [-s]: the app's answer, or a question in the terminal.
ask() {
  local -n out="$1"
  if [[ -v "answer[$2]" ]]; then out="${answer[$2]}"
  elif [[ -n "$answers" ]]; then die "The setup needs one more answer ($2). Open Musiplex Server and try again."
  elif [[ "${4:-}" = -s ]]; then read -rsp "$3" out; echo
  else read -rp "$3" out; fi
}
if command -v apt-get >/dev/null; then pm=apt          # Debian, Ubuntu, Mint, Raspberry Pi OS
elif command -v pacman >/dev/null; then pm=pacman     # Arch, CachyOS, Manjaro, EndeavourOS
elif command -v dnf >/dev/null; then pm=dnf           # Fedora
else die "This setup is for Debian, Ubuntu, Linux Mint, Raspberry Pi OS, Arch, CachyOS, Manjaro, EndeavourOS and Fedora."; fi
command -v systemctl >/dev/null || die "This setup needs systemd."

here="$(cd "$(dirname "$0")" && pwd)"
src="$(cd "$here/../.." && pwd)"
dest=/opt/musiplex                   # the programs (replaced on each update)
data=/var/lib/musiplex-cloud         # accounts and everyone's songs (kept)
tls=/var/lib/musiplex-caddy          # Caddy's certificates (the first server only)
conf=/etc/musiplex-online            # this computer's own settings
py="$dest/venv/bin/python"
umask 022
mkdir -p "$conf"
chmod 700 "$conf"

pkg_install() {   # install packages with this computer's own package manager
  case "$pm" in
    apt) apt-get install -y -qq "$@" </dev/null >/dev/null ;;
    dnf) dnf install -y -q "$@" </dev/null >/dev/null ;;
    pacman)
      # Arch installs new packages only on an up-to-date system: if the package list is out of date,
      # bring the system up to date first (what pacman -Syu does).
      pacman -S --needed --noconfirm "$@" </dev/null >/dev/null 2>&1 || {
        echo "Updating the system first (Arch needs that before it installs something new)…"
        pacman -Syu --needed --noconfirm "$@" </dev/null >/dev/null; } ;;
  esac
}

say "Installing what it needs (Python, curl)"
case "$pm" in
  apt) export DEBIAN_FRONTEND=noninteractive
       apt-get update -qq </dev/null
       pkg_install python3 python3-venv curl ca-certificates ;;
  pacman) pkg_install python curl ca-certificates ;;
  dnf) pkg_install python3 curl ca-certificates shadow-utils util-linux ;;
esac

say "Copying Musiplex to $dest"
id musiplex >/dev/null 2>&1 || useradd --system --home-dir "$data" --shell "$(command -v nologin || echo /usr/sbin/nologin)" musiplex
mkdir -p "$dest" "$data"
if [[ "$src" != "$dest" ]]; then
  rm -rf "$dest/Linux" "$dest/Client"
  cp -r "$src/Linux" "$src/Client" "$dest/"
fi
# A Python upgrade (Arch, CachyOS) breaks the old copy: start it again if it doesn't run.
"$py" -c "import sys" >/dev/null 2>&1 || rm -rf "$dest/venv"
[[ -x "$py" ]] || python3 -m venv "$dest/venv"
"$py" -m pip install --quiet --upgrade pip </dev/null
"$py" -m pip install --quiet --upgrade aiohttp mutagen </dev/null
chown -R musiplex:musiplex "$data"
chmod 700 "$data"

free_port() {   # the first port from $1 up that nothing is listening on
  "$py" - "$1" <<'PY'
import socket, subprocess, sys, time
p = first = int(sys.argv[1])
tries = 0
while p < first + 50:
    s = socket.socket()
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)     # a connection that just closed is no program using it
    try:
        s.bind(("0.0.0.0", p)); print(p); break
    except OSError:
        tries += 1
        if p == first and tries < 6:                            # something that is just stopping
            time.sleep(0.5)
            continue
        try:
            who = subprocess.run(["ss", "-Htanp", f"sport = :{p}"], capture_output=True, text=True, timeout=5).stdout.strip()
        except (OSError, subprocess.SubprocessError):
            who = ""
        print(f"Port {p} is used by another program here, so Musiplex takes the next one. {who[:300]}", file=sys.stderr)
        p += 1
    finally:
        s.close()
PY
}

# ---- first server or backup
if grep -q '"role": "backup"' "$data/node.json" 2>/dev/null; then role=backup
elif [[ -f "$conf/role" ]]; then role="$(cat "$conf/role")"
else
  say "Is this your first Musiplex server?"
  echo "  1) Yes, my first (or only) server"
  echo "  2) No, a backup for my first server (an Android device or another computer): it keeps a"
  echo "     copy of everything and takes over when that one is off"
  ask pick role "Type 1 or 2: "
  case "$pick" in 2|backup) role=backup ;; *) role=main ;; esac
fi
echo "$role" > "$conf/role"

# ---- router ports, or Tailscale (4.4)
if grep -q '"net": "tailscale"' "$data/node.json" 2>/dev/null; then net=tailscale
elif [[ -f "$conf/net" ]]; then net="$(cat "$conf/net")"
elif [[ -f "$conf/domain" || ( -n "$answers" && ! -v "answer[net]" ) ]]; then net=ports
else
  say "How do your devices reach it?"
  echo "  1) Ports on my router: works everywhere, with a free address from duckdns.org"
  echo "  2) Tailscale: nothing to set on the router, but every device needs the free Tailscale app,"
  echo "     signed in with the same account"
  [[ "$role" = backup ]] && echo "  Choose the same as on your first server."
  ask pick net "Type 1 or 2: "
  case "$pick" in 2|tailscale) net=tailscale ;; *) net=ports ;; esac
fi
echo "$net" > "$conf/net"
if [[ "$net" = tailscale ]]; then
  tail_ip="$("$py" -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import pair_code; print(pair_code.tail_ip() or "")' "$dest/Linux/cloud")"
  [[ -n "$tail_ip" || -f "$data/node.json" ]] || { rm -f "$conf/net"; die "Tailscale isn't on here yet. Install it (https://tailscale.com/download/linux), run: sudo tailscale up   Then run this again."; }
fi

# ---- free address (DuckDNS)
if [[ "$net" = tailscale ]]; then domain="$tail_ip"
elif [[ -f "$conf/domain" ]]; then
  domain="$(cat "$conf/domain")"
else
  say "Your free address (duckdns.org)"
  cat <<'TXT'
Musiplex needs an address on the internet that always points at your home. DuckDNS gives one
for free (no card):
  1. On any device, open https://www.duckdns.org and sign in (Google, GitHub… any of them).
  2. Type a name, e.g. sam-music, and press "add domain".
  3. Keep the page open: you need the name and the token at the top of the page.
TXT
  [[ "$role" = backup ]] && echo "For a backup, use the same name and token as your first server."
  ask sub sub "The name you picked (the part before .duckdns.org): "
  sub="$(printf %s "$sub" | tr 'A-Z' 'a-z' | sed 's/\.duckdns\.org$//')"
  [[ "$sub" =~ ^[a-z0-9-]+$ ]] || die "That name has characters DuckDNS doesn't use."
  ask token token "Your DuckDNS token (it won't show as you paste): " -s
  [[ "$token" =~ ^[0-9a-f-]{36}$ ]] || die "That doesn't look like a DuckDNS token (36 letters, numbers and dashes)."
  ( umask 077; printf 'url = "https://www.duckdns.org/update?domains=%s&token=%s&ip="\n' "$sub" "$token" > "$conf/duckdns" )
  unset token
  [[ "${MUSIPLEX_SETUP_TEST:-}" = 1 || "$(curl -fsS --max-time 15 -K "$conf/duckdns" || true)" = "OK" ]] ||
    { rm -f "$conf/duckdns"; die "DuckDNS didn't accept that name and token. Check both on duckdns.org and run this again."; }
  domain="$sub.duckdns.org"
  echo "$domain" > "$conf/domain"
  echo "DuckDNS now points $domain at your home."
fi
if [[ "$net" = ports && -f "$conf/duckdns" ]]; then
  # Your home network (like 192.168.1): the address is only updated from there (3.3.6).
  net="$("$py" -c 'import ipaddress,socket
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)
try:
    s.connect(("192.0.2.1",9)); ip=s.getsockname()[0]
    print(".".join(ip.split(".")[:3]) if ipaddress.IPv4Address(ip).is_private else "")
except OSError: print("")' 2>/dev/null)"
  [[ -n "$net" ]] && echo "$net" > "$conf/home-net"
  cat > /etc/systemd/system/musiplex-duckdns.service <<EOF
[Unit]
Description=Musiplex Online: keep DuckDNS pointing at this home
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/bin/sh $dest/Linux/cloud/duckdns-home.sh $conf $py
EOF
  cat > /etc/systemd/system/musiplex-duckdns.timer <<'EOF'
[Unit]
Description=Musiplex Online: update DuckDNS every 5 minutes

[Timer]
OnBootSec=30
OnUnitActiveSec=5min

[Install]
WantedBy=timers.target
EOF
fi

# ---- ports
if [[ "$net" = tailscale ]]; then http_port=0; https_port=0
elif [[ -f "$conf/ports" ]]; then
  read -r http_port https_port < "$conf/ports"
else
  systemctl stop musiplex-caddy musiplex-cloud 2>/dev/null || true
  if [[ "$role" = main ]]; then http_port="$(free_port 80)"; https_port="$(free_port 443)"
  else http_port=0; https_port="$(free_port 8443)"; fi
  [[ -n "$https_port" ]] || die "Couldn't find a free port for HTTPS."
  echo "$http_port $https_port" > "$conf/ports"
fi

# ---- the musiplex-cloud command and the service
cat > /usr/local/bin/musiplex-cloud <<EOF
#!/bin/sh
# Accounts and invites: musiplex-cloud adduser NAME | invite | passwd NAME | deluser NAME | users
#                       | email NAME EMAIL | google (Continue with Google) | address | pair (add a backup) | servers | unpair PORT
[ "\$(id -u)" = 0 ] || exec sudo "\$0" "\$@"
cd /
exec runuser -u musiplex -- env MUSIPLEX_CLOUD_DATA=$data MUSIPLEX_HTTPS_PORT=$https_port XDG_DATA_HOME=$tls \\
  $py $dest/Linux/cloud/musiplex_cloud.py --data $data "\$@"
EOF
chmod 755 /usr/local/bin/musiplex-cloud

mkdir -p "$tls"
chown musiplex:musiplex "$tls"
chmod 700 "$tls"
cat > /etc/systemd/system/musiplex-cloud.service <<EOF
[Unit]
Description=Musiplex Online
After=network-online.target
Wants=network-online.target

[Service]
User=musiplex
Environment=MUSIPLEX_CLOUD_DATA=$data XDG_DATA_HOME=$tls MUSIPLEX_STATUS_DIR=/run/musiplex-cloud
ExecStartPre=+/bin/bash $dest/Linux/cloud/venv-check.sh $dest
ExecStart=$py $dest/Linux/cloud/musiplex_cloud.py --data $data --port 8780 serve
TimeoutStartSec=300
RuntimeDirectory=musiplex-cloud
RuntimeDirectoryMode=0755
Restart=always
RestartSec=3
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=$data
ReadOnlyPaths=$tls
ProtectHome=true
PrivateTmp=true
CapabilityBoundingSet=
PrivateDevices=true
ProtectClock=true
ProtectHostname=true
ProtectKernelLogs=true
ProtectKernelModules=true
ProtectKernelTunables=true
ProtectControlGroups=true
LockPersonality=true
RestrictRealtime=true
RestrictSUIDSGID=true
RestrictNamespaces=true
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX AF_NETLINK
SystemCallArchitectures=native

[Install]
WantedBy=multi-user.target
EOF

if [[ "$role" = main && "$net" = ports ]]; then
  say "HTTPS for $domain (Caddy)"
  had_caddy=""
  command -v caddy >/dev/null && had_caddy=1
  if [[ -z "$had_caddy" ]]; then
    if [[ "$pm" = apt ]]; then
      pkg_install debian-keyring debian-archive-keyring apt-transport-https gnupg
      curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
      curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt > /etc/apt/sources.list.d/caddy-stable.list
      apt-get update -qq </dev/null
    fi
    pkg_install caddy     # Arch and Fedora have Caddy in their own repositories
    # Its own Caddy runs as Musiplex's, below; the one the package starts isn't needed.
    systemctl disable --now caddy >/dev/null 2>&1 || true
    touch "$conf/caddy-was-installed-by-musiplex"
  fi
  cat > "$conf/Caddyfile" <<EOF
{
	http_port $http_port
	https_port $https_port
	admin off
	default_sni $domain$( [[ "${MUSIPLEX_SETUP_TEST:-}" = 1 ]] && printf '\n\tlocal_certs' )
	servers {
		protocols h1 h2
		timeouts {
			read_header 15s
			idle 5m
		}
	}
}

http://$domain {
	redir https://$domain{uri} permanent
}

$domain {
	header Strict-Transport-Security "max-age=31536000"
	reverse_proxy 127.0.0.1:8780 {
		flush_interval -1
	}
}
EOF
  chmod 644 "$conf/Caddyfile"
  # A Caddy of its own (as the musiplex user), so any web server already on this computer is left
  # alone, and Musiplex can read the certificate to share it with a backup.
  cat > /etc/systemd/system/musiplex-caddy.service <<EOF
[Unit]
Description=Musiplex Online HTTPS (Caddy)
After=network-online.target
Wants=network-online.target

[Service]
User=musiplex
Environment=XDG_DATA_HOME=$tls XDG_CONFIG_HOME=$tls
ExecStart=$(command -v caddy) run --config $conf/Caddyfile --adapter caddyfile
Restart=always
RestartSec=3
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=$tls
ProtectHome=true
PrivateTmp=true
UMask=0077
PrivateDevices=true
ProtectClock=true
ProtectHostname=true
ProtectKernelLogs=true
ProtectKernelModules=true
ProtectKernelTunables=true
ProtectControlGroups=true
LockPersonality=true
RestrictRealtime=true
RestrictSUIDSGID=true
RestrictNamespaces=true
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX AF_NETLINK
SystemCallArchitectures=native

[Install]
WantedBy=multi-user.target
EOF
  chmod 755 "$conf"            # the Caddyfile is read by the musiplex user (no secrets in it)
  chmod 600 "$conf/duckdns" 2>/dev/null || true
  caddy validate --config "$conf/Caddyfile" --adapter caddyfile >/dev/null 2>&1 ||
    die "Caddy didn't like its settings: caddy validate --config $conf/Caddyfile --adapter caddyfile"
  musiplex-cloud address "https://$domain" >/dev/null
else
  systemctl disable --now musiplex-caddy >/dev/null 2>&1 || true
  rm -f /etc/systemd/system/musiplex-caddy.service
fi
if [[ "$net" = tailscale ]]; then
  systemctl disable --now musiplex-duckdns.timer >/dev/null 2>&1 || true
  # Only from Tailscale's own addresses, if this computer has a firewall turned on.
  if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow in on tailscale0 to any port 8780 proto tcp >/dev/null
  fi
  if command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd --quiet --permanent --add-rich-rule='rule family="ipv4" source address="100.64.0.0/10" port port="8780" protocol="tcp" accept'
    firewall-cmd --quiet --reload
  fi
fi

# Open the port(s) if this computer has a firewall turned on (ufw: Ubuntu, CachyOS; firewalld: Fedora).
if command -v ufw >/dev/null && ufw status 2>/dev/null | grep -q "Status: active"; then
  for p in $http_port $https_port; do [[ "$p" != 0 ]] && ufw allow "$p/tcp" >/dev/null; done
fi
if command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
  for p in $http_port $https_port; do [[ "$p" != 0 ]] && firewall-cmd --quiet --permanent --add-port="$p/tcp"; done
  firewall-cmd --quiet --reload
fi

# ---- the guard (4.1): from the internet, only Musiplex's own ports can be reached (firewall.py)
say "Blocking every other port from the internet"
bash "$dest/Linux/cloud/guard.sh" "$dest" "$http_port" "$https_port" $([[ "$net" = tailscale ]] && echo tailscale) || true

# ---- a laptop: keep it awake (a server that sleeps can't play your music)
if compgen -G "/sys/class/power_supply/BAT*" >/dev/null; then
  if [[ ! -f "$conf/awake" ]]; then
    say "This is a laptop"
    echo "A server has to stay awake. Musiplex can keep this laptop from going to sleep, even with the"
    echo "lid closed, while it's on. Keep it plugged in. (The screen still turns off as usual.)"
    ask awake awake "Keep this laptop awake? [Y/n]: "
    case "$awake" in [nN]*) echo no > "$conf/awake" ;; *) echo yes > "$conf/awake" ;; esac
  fi
  if [[ "$(cat "$conf/awake")" = yes ]]; then
    cat > /etc/systemd/system/musiplex-awake.service <<EOF
[Unit]
Description=Musiplex Online: keep this laptop awake, even with the lid closed

[Service]
ExecStart=$(command -v systemd-inhibit) --what=sleep:handle-lid-switch --who=Musiplex "--why=Musiplex Online is serving your music" --mode=block $(command -v sleep) infinity
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable --now musiplex-awake >/dev/null 2>&1 || true
  else
    systemctl disable --now musiplex-awake >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/musiplex-awake.service
  fi
fi

if [[ "$role" = backup ]] && ! grep -q '"role": "backup"' "$data/node.json" 2>/dev/null; then
  say "Join your first server"
  echo "On your first server, run:   musiplex-cloud pair"
  echo "(Android: in Termux. Linux: in a terminal.) It shows a code like 7K3Q-D2XM-9APB-40RT (no letter O: round characters are zeros)."
  ask code code "Type the code here: "
  if [[ "$net" = tailscale ]]; then
    musiplex-cloud join "$code"
  else
  ask outside outside "The router's outside port for this backup [8444; the next free one if another backup has it]: "
  outside="${outside:-8444}"
  [[ "$outside" =~ ^[0-9]+$ ]] || die "That isn't a port number."
  echo "$outside" > "$conf/outside"
  musiplex-cloud join "$code" --port "$outside" --https-port "$https_port" --domain "$domain"
  # Another backup may have that port already: then the first server gave this one the next free one.
  given="$(sed -nE 's/.*"public": *"https:\/\/[^":]+:([0-9]+)".*/\1/p' "$data/node.json" 2>/dev/null | head -n 1)"
  [ -n "$given" ] && [ "$given" != "$outside" ] && { outside="$given"; echo "$outside" > "$conf/outside"; }
  fi
fi
[[ "$role" = main && "$net" = tailscale && -n "$tail_ip" ]] && { say "Your Tailscale address"; musiplex-cloud tailscale; }

say "Starting it (and whenever this computer turns on)"
systemctl daemon-reload
units="musiplex-cloud"
[[ "$role" = main && "$net" = ports ]] && units="$units musiplex-caddy"
for u in $units; do systemctl enable "$u" >/dev/null 2>&1; systemctl restart "$u"; done
[[ "$net" = ports && -f "$conf/duckdns" && "${MUSIPLEX_SETUP_TEST:-}" != 1 ]] && systemctl enable --now musiplex-duckdns.timer >/dev/null 2>&1 || true

if [[ "$role" = main ]] && ! musiplex-cloud users | grep -qw owner; then
  say "Make your own account (you'll be the owner, who can invite others)"
  ask owner owner "Your name (lowercase letters or numbers, e.g. sam): "
  if [[ -n "$answers" ]]; then
    printf '%s\n' "${answer[password]:-}" | musiplex-cloud adduser "$owner" --password-stdin --email "${answer[email]:-}"
  else
    musiplex-cloud adduser "$owner"
  fi
fi

# ---- the Musiplex Server app (in the app menu: is it running, invites, a backup, updates)
version="$(sed -n 's/^VERSION = "\(.*\)"/\1/p' "$dest/Linux/musiplex_server.py" | head -1)"
mkdir -p /usr/share/applications /usr/share/icons/hicolor/scalable/apps
install -m 644 "$dest/Linux/cloud/musiplex-server.svg" /usr/share/icons/hicolor/scalable/apps/musiplex-server.svg
cat > /usr/share/applications/musiplex-server.desktop <<EOF
[Desktop Entry]
Type=Application
Name=Musiplex Server
GenericName=Music server
Comment=Your Musiplex Online server: is it running, invite someone, add a backup
Exec=$py $dest/Linux/cloud/server_app.py
Icon=musiplex-server
Terminal=false
Categories=Network;AudioVideo;
Keywords=musiplex;server;online;music;backup;
StartupWMClass=MusiplexServer
EOF
command -v update-desktop-database >/dev/null && update-desktop-database -q /usr/share/applications 2>/dev/null || true
command -v gtk-update-icon-cache >/dev/null && gtk-update-icon-cache -q -f /usr/share/icons/hicolor 2>/dev/null || true

ok=""
for _ in $(seq 1 15); do
  if [[ "$(curl -fsS --max-time 3 http://127.0.0.1:8780/ping 2>/dev/null || true)" = "musiplex" ]]; then ok=1; break; fi
  sleep 2
done
lan="$("$py" -c 'import socket; s=socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.connect(("192.0.2.1", 9)); print(s.getsockname()[0])' 2>/dev/null || echo "this computer's address")"
"$py" - "$dest/server-info.json" "$role" "$domain" "$lan" "$http_port" "$https_port" "$(cat "$conf/outside" 2>/dev/null || echo 0)" "$version" "${ok:+1}" "$net" <<'PY'
import json, sys
f, role, domain, lan, http, https, outside, version, ok, net = sys.argv[1:]
if net == "tailscale": domain += ":8780"
json.dump({"role": role, "domain": domain, "lan": lan, "http_port": int(http), "https_port": int(https),
           "outside": int(outside), "version": version, "ok": ok == "1", "net": net}, open(f, "w"), indent=1)
PY
chmod 644 "$dest/server-info.json"

echo
if [[ -n "$ok" ]]; then echo "Musiplex Online is running on this computer."; else
  echo "It didn't answer yet. Its log: journalctl -u musiplex-cloud -n 50"; fi
if [[ "$net" = tailscale ]]; then
  cat <<EOF

Your address over Tailscale:  http://$domain:8780

Install Tailscale on your phone and computers (tailscale.com/download) and sign in with the same
account. There's nothing to set on your router.
EOF
  [[ "$role" = main ]] && cat <<EOF

  - Sign in on your devices: in Musiplex, menu › Musiplex Online, type http://$domain:8780
  - Add a backup server (Android, Linux, Windows or Mac): sudo musiplex-cloud pair
EOF
  echo "  - Logs: journalctl -u musiplex-cloud -f"
elif [[ "$role" = backup ]]; then
  outside="$(cat "$conf/outside" 2>/dev/null || echo 8444)"
  cat <<EOF

This backup's address:  https://$domain:$outside   (the apps find it by themselves)

Set up your router:
  - Give this computer a fixed address on your network:  $lan
  - Forward TCP port $outside → $lan port $https_port
Then turn your first server off for a minute and check that the apps keep playing.
  - Logs: journalctl -u musiplex-cloud -f
  - Every other port is blocked from the internet: sudo musiplex-firewall status   (open PORT, off)
EOF
else
  cat <<EOF

Your address:  https://$domain

Set up your router (in its settings page, usually http://192.168.1.1 or http://192.168.0.1):
  - Give this computer a fixed address on your network:  $lan
  - Forward TCP port 80  → $lan port $http_port
  - Forward TCP port 443 → $lan port $https_port
Then, to fetch the HTTPS certificate straight away:  sudo systemctl restart musiplex-caddy
Check it from mobile data (Wi‑Fi off): https://$domain

  - Sign in on your devices: in Musiplex, menu › Musiplex Online, type $domain.
  - Invite someone: sudo musiplex-cloud invite   (or Settings › Account › Invite Someone)
  - Add a backup server (an Android device or another computer): sudo musiplex-cloud pair
  - Logs: journalctl -u musiplex-cloud -f   (and -u musiplex-caddy)
  - Every other port is blocked from the internet: sudo musiplex-firewall status   (open PORT, off)
EOF
  [[ -f /etc/systemd/system/musiplex-awake.service ]] &&
    echo "  - This laptop stays awake while Musiplex Online runs. To let it sleep again:  sudo systemctl disable --now musiplex-awake"
  true
fi
