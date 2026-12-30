#!/data/data/com.termux/files/usr/bin/bash
# Musiplex Online on an Android phone, tablet or TV box that stays at home, plugged in, on Wi‑Fi.
# Runs inside the Termux app (no root). See ANDROID.md next to this file for the whole walk-through.
#
#   bash setup-android.sh                     a free name from duckdns.org (it asks for it)
#   bash setup-android.sh music.example.com   your own name (point it at your home's address first)
#
# Run it again at any time to update Musiplex; your accounts, songs and settings stay.
#
# It asks whether this is your first Musiplex server or a backup for it (3.2): a backup keeps a
# copy of everything and takes over by itself when the first one is off (musiplex_pair.py).
set -euo pipefail

say() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
die() { printf '\n\033[31m%s\033[0m\n' "$*" >&2; exit 1; }

case "${PREFIX:-}" in *com.termux*) ;; *) die "Run this inside the Termux app on the Android device." ;; esac

here="$(cd "$(dirname "$0")" && pwd)"
src="$(cd "$here/../.." && pwd)"
app="$HOME/musiplex-app"            # the programs (replaced on each update)
data="$HOME/musiplex-cloud"         # accounts and everyone's songs (kept)
conf="$HOME/.config/musiplex-online"
sv="$PREFIX/var/service"
py="$app/venv/bin/python"
[ "$src" != "$app" ] || die "Run it from the downloaded copy (e.g. ~/Musiplex), not from $app."

say "Installing what it needs (Python, Caddy for HTTPS, a service keeper)"
pkg install -y python caddy termux-services curl

say "Copying Musiplex to $app"
mkdir -p "$app"
rm -rf "$app/Linux" "$app/Client"
cp -R "$src/Linux" "$src/Client" "$app/"
if [ ! -x "$py" ]; then python -m venv "$app/venv"; fi
"$py" -m pip install -q --upgrade pip >/dev/null
if ! "$py" -m pip install -q --upgrade aiohttp mutagen; then
  echo "Building the fast parts didn't work here; using the plain-Python versions instead."
  AIOHTTP_NO_EXTENSIONS=1 MULTIDICT_NO_EXTENSIONS=1 YARL_NO_EXTENSIONS=1 FROZENLIST_NO_EXTENSIONS=1 \
    PROPCACHE_NO_EXTENSIONS=1 "$py" -m pip install -q --upgrade aiohttp mutagen
fi

umask 077
mkdir -p "$conf" "$data"
if grep -q '"role": "backup"' "$data/node.json" 2>/dev/null; then role=backup
elif [ -f "$conf/role" ]; then role="$(cat "$conf/role")"
elif [ -f "$conf/domain" ]; then role=main
else
  say "Is this your first Musiplex server?"
  echo "  1) Yes, my first (or only) server"
  echo "  2) No, a backup for my first server: it keeps a copy and takes over when that one is off"
  read -rp "Type 1 or 2: " pick
  case "$pick" in 2) role=backup ;; *) role=main ;; esac
fi
echo "$role" > "$conf/role"
if grep -q '"net": "tailscale"' "$data/node.json" 2>/dev/null; then net=tailscale
elif [ -f "$conf/net" ]; then net="$(cat "$conf/net")"
elif [ -n "${1:-}" ] || [ -f "$conf/domain" ]; then net=ports
else
  say "How do your devices reach it?"
  echo "  1) Ports on my router: works everywhere, with a free address from duckdns.org"
  echo "  2) Tailscale: nothing to set on the router, but every device needs the free Tailscale app,"
  echo "     signed in with the same account"
  [ "$role" = backup ] && echo "  Choose the same as on your first server."
  read -rp "Type 1 or 2: " pick
  case "$pick" in 2) net=tailscale ;; *) net=ports ;; esac
fi
echo "$net" > "$conf/net"
domain="${1:-}"
if [ "$net" = tailscale ]; then
  domain="$("$py" -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import pair_code; print(pair_code.tail_ip() or "")' "$app/Linux/cloud")"
  [ -n "$domain" ] || [ -f "$data/node.json" ] || { rm -f "$conf/net"; die "Tailscale isn't on here yet. Install the Tailscale app from the Play Store, sign in, turn it on, and run this again."; }
elif [ -n "$domain" ]; then
  domain="$(printf %s "$domain" | tr 'A-Z' 'a-z')"
  rm -f "$conf/duckdns"
elif [ -f "$conf/domain" ]; then
  domain="$(cat "$conf/domain")"
else
  say "Your free address (duckdns.org)"
  echo "On any device, open https://www.duckdns.org, sign in, type a name and press \"add domain\"."
  read -rp "The name you picked (the part before .duckdns.org): " sub
  sub="$(printf %s "$sub" | tr 'A-Z' 'a-z' | sed 's/\.duckdns\.org$//')"
  [[ "$sub" =~ ^[a-z0-9-]+$ ]] || die "That name has characters DuckDNS doesn't use."
  read -rsp "Your DuckDNS token (top of the duckdns.org page; it won't show as you paste): " token; echo
  [[ "$token" =~ ^[0-9a-f-]{36}$ ]] || die "That doesn't look like a DuckDNS token (36 letters, numbers and dashes)."
  printf 'url = "https://www.duckdns.org/update?domains=%s&token=%s&ip="\n' "$sub" "$token" > "$conf/duckdns"
  unset token
  domain="$sub.duckdns.org"
fi
if [ "$net" = ports ]; then
[[ "$domain" =~ ^[a-z0-9.-]+\.[a-z]{2,}$ ]] || die "\"$domain\" doesn't look like an address."
printf %s "$domain" > "$conf/domain"
if [ -f "$conf/duckdns" ]; then
  [ "$(curl -fsS --max-time 15 -K "$conf/duckdns" || true)" = "OK" ] ||
    die "DuckDNS didn't accept that name and token. Check both on duckdns.org, then: rm $conf/duckdns $conf/domain and run this again."
  echo "DuckDNS now points $domain at your home."
fi
fi

if [ "$net" = tailscale ]; then
  [ -d "$sv/musiplex-caddy" ] && { SVDIR="$sv" sv down musiplex-caddy >/dev/null 2>&1 || true; rm -rf "$sv/musiplex-caddy"; }
elif [ "$role" = backup ]; then
  # The backup has no Caddy: Musiplex serves HTTPS itself, with a copy of the first server's
  # certificate, on its own port. The router sends a second outside port (8444) to it.
  free_port() {
    "$py" - "$1" <<'PY'
import socket, sys
p = int(sys.argv[1])
while p < int(sys.argv[1]) + 50:
    s = socket.socket()
    try:
        s.bind(("0.0.0.0", p)); print(p); break
    except OSError:
        p += 1
    finally:
        s.close()
PY
  }
  [ -d "$sv/musiplex-online" ] && SVDIR="$sv" sv down musiplex-online >/dev/null 2>&1 || true
  [ -d "$sv/musiplex-caddy" ] && { SVDIR="$sv" sv down musiplex-caddy >/dev/null 2>&1 || true; rm -rf "$sv/musiplex-caddy"; }
  if [ -f "$conf/ports" ]; then read -r _ https_port < "$conf/ports"; else
    https_port="$(free_port 8443)"; echo "0 $https_port" > "$conf/ports"; fi
  outside="$(cat "$conf/outside" 2>/dev/null || echo 8444)"
fi

if [ "$role" = main ] && [ "$net" = ports ]; then
say "HTTPS for $domain (Caddy)"
# Android apps can't use ports 80 and 443, so Caddy listens on 8080 and 8443 (or the next free
# ones, if another app such as a web server already uses them) and the router forwards 80 and
# 443 to them. The ports are kept once chosen. Caddy's admin port is off, so no other app can
# change it.
free_port() {   # the first port from $1 up that nothing else is listening on
  "$py" - "$1" <<'PY'
import socket, sys
p = int(sys.argv[1])
while p < int(sys.argv[1]) + 50:
    s = socket.socket()
    try:
        s.bind(("0.0.0.0", p)); print(p); break
    except OSError:
        p += 1
    finally:
        s.close()
PY
}
if [ -f "$conf/ports" ]; then
  read -r http_port https_port < "$conf/ports"
else
  for s in musiplex-caddy; do [ -d "$sv/$s" ] && SVDIR="$sv" sv down "$s" >/dev/null 2>&1 || true; done
  http_port="$(free_port 8080)"
  https_port="$(free_port 8443)"
  [ -n "$http_port" ] && [ -n "$https_port" ] || die "Couldn't find free ports for HTTPS."
  echo "$http_port $https_port" > "$conf/ports"
fi
echo "Caddy will use ports $http_port and $https_port on this device."
cat > "$conf/Caddyfile" <<EOF
{
	http_port $http_port
	https_port $https_port
	admin off
	default_sni $domain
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
"$PREFIX/bin/caddy" validate --config "$conf/Caddyfile" --adapter caddyfile >/dev/null 2>&1 ||
  die "Caddy didn't like its settings: caddy validate --config $conf/Caddyfile --adapter caddyfile"
fi

say "The musiplex-cloud command"
cat > "$PREFIX/bin/musiplex-cloud" <<EOF
#!$PREFIX/bin/sh
# Accounts and invites: musiplex-cloud adduser NAME | invite | passwd NAME | deluser NAME | users
#                       | email NAME EMAIL | google (Continue with Google) | address | pair (add a backup) | servers | unpair PORT
exec $py $app/Linux/cloud/musiplex_cloud.py --data $data "\$@"
EOF
chmod 755 "$PREFIX/bin/musiplex-cloud"
if [ "$role" = main ] && [ "$net" = tailscale ]; then
  [ -n "$domain" ] && musiplex-cloud tailscale
elif [ "$role" = main ]; then
  musiplex-cloud address "https://$domain" >/dev/null
elif ! grep -q '"role": "backup"' "$data/node.json" 2>/dev/null; then
  say "Join your first server"
  echo "On your first server, in Termux (or a terminal on Linux), run:   musiplex-cloud pair"
  echo "It shows a code like 7K3Q-D2XM-9APB-40RT (no letter O: round characters are zeros)."
  read -rp "Type the code here: " code
  if [ "$net" = tailscale ]; then
    musiplex-cloud join "$code"
  else
  read -rp "The router's outside port for this backup [8444; the next free one if another backup has it]: " outside
  outside="${outside:-8444}"
  [[ "$outside" =~ ^[0-9]+$ ]] || die "That isn't a port number."
  echo "$outside" > "$conf/outside"
  musiplex-cloud join "$code" --port "$outside" --https-port "$https_port" --domain "$domain"
  # Another backup may have that port already: then the first server gave this one the next free one.
  given="$(sed -nE 's/.*"public": *"https:\/\/[^":]+:([0-9]+)".*/\1/p' "$data/node.json" 2>/dev/null | head -n 1)"
  [ -n "$given" ] && [ "$given" != "$outside" ] && { outside="$given"; echo "$outside" > "$conf/outside"; }
  fi
fi

say "Keeping it running (termux-services), and starting it when the device turns on (Termux:Boot)"
service() {   # name, command
  mkdir -p "$sv/$1/log"
  printf '#!%s/bin/sh\nexec 2>&1\n%s\n' "$PREFIX" "$2" > "$sv/$1/run"
  chmod 755 "$sv/$1/run"
  ln -sf "$PREFIX/share/termux-services/svlogger" "$sv/$1/log/run"
}
service musiplex-online "exec $py $app/Linux/cloud/musiplex_cloud.py --data $data serve"
[ "$role" = main ] && [ "$net" = ports ] && service musiplex-caddy "exec $PREFIX/bin/caddy run --config $conf/Caddyfile --adapter caddyfile"
if [ "$net" = ports ] && [ -f "$conf/duckdns" ]; then
  # Your home network (like 192.168.1): the address is only updated from there (3.3.6).
  net="$("$py" -c 'import ipaddress,socket
s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)
try:
    s.connect(("192.0.2.1",9)); ip=s.getsockname()[0]
    print(".".join(ip.split(".")[:3]) if ipaddress.IPv4Address(ip).is_private else "")
except OSError: print("")' 2>/dev/null)"
  [ -n "$net" ] && echo "$net" > "$conf/home-net"
  service musiplex-duckdns "while true; do $PREFIX/bin/sh $app/Linux/cloud/duckdns-home.sh $conf $py; sleep 300; done"
else
  rm -rf "$sv/musiplex-duckdns"
fi
mkdir -p "$HOME/.termux/boot"
cat > "$HOME/.termux/boot/musiplex-online" <<EOF
#!$PREFIX/bin/sh
# Termux:Boot runs this when the device starts: keep the CPU awake and start the services.
termux-wake-lock
. $PREFIX/etc/profile.d/start-services.sh
EOF
chmod 755 "$HOME/.termux/boot/musiplex-online"
termux-wake-lock || true
set +u
. "$PREFIX/etc/profile.d/start-services.sh"
set -u
export SVDIR="$sv"
sleep 6        # runsvdir looks for new services every 5 seconds
for s in musiplex-online musiplex-caddy musiplex-duckdns; do
  [ -d "$sv/$s" ] || continue
  sv-enable "$s" >/dev/null 2>&1 || true
  sv restart "$s" >/dev/null 2>&1 || true
done

if [ "$role" = main ] && ! musiplex-cloud users | grep -qw owner; then
  say "Make your own account (you'll be the owner, who can invite others)"
  read -rp "Your name (lowercase letters or numbers, e.g. sam): " owner
  musiplex-cloud adduser "$owner"
fi

ok=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
  if [ "$(curl -fsS --max-time 3 http://127.0.0.1:8780/ping 2>/dev/null || true)" = "musiplex" ]; then ok=1; break; fi
  sleep 2
done
lan="$("$py" -c 'import socket; s=socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.connect(("192.0.2.1", 9)); print(s.getsockname()[0])' 2>/dev/null || echo "this device's Wi-Fi address")"

echo
if [ "$net" = tailscale ]; then
  if [ -n "$ok" ]; then echo "Musiplex Online is running on this device."; else
    echo "It didn't answer yet. Its log: tail $PREFIX/var/log/sv/musiplex-online/current"; fi
  cat <<EOF

Your address over Tailscale:  http://$domain:8780

Install Tailscale on your phone and computers (tailscale.com/download) and sign in with the same
account. There's nothing to set on your router.
  - Sign in on your devices: in Musiplex, menu › Musiplex Online, type the address above.
  - Add a backup server (Android, Linux, Windows or Mac), on your first server: musiplex-cloud pair
  - Logs: tail $PREFIX/var/log/sv/musiplex-online/current
EOF
  exit 0
fi
if [ "$role" = backup ]; then
  if [ -n "$ok" ]; then echo "The backup server is running on this device. It copies everything from your first server now."; else
    echo "It didn't answer yet. Its log: tail $PREFIX/var/log/sv/musiplex-online/current"; fi
  cat <<EOF

This backup's address:  https://$domain:$outside   (the apps find it by themselves)

Set up your router:
  - Give this device a fixed address on your network:  $lan
  - Forward TCP port $outside → $lan port $https_port
Then turn your first server off for a minute and check that the apps keep playing.
  - Logs: tail $PREFIX/var/log/sv/musiplex-online/current
EOF
  exit 0
fi
if [ -n "$ok" ]; then echo "Musiplex Online is running on this device."; else
  echo "Musiplex Online didn't answer yet. Its log: tail $PREFIX/var/log/sv/musiplex-online/current"; fi
cat <<EOF

Your address:  https://$domain

If you haven't yet, set up your router (ANDROID.md, step 4):
  - Give this device a fixed address on your network:  $lan
  - Forward TCP port 80  → $lan port $http_port
  - Forward TCP port 443 → $lan port $https_port
Then, to fetch the HTTPS certificate straight away:  sv restart musiplex-caddy
Check it from mobile data (Wi‑Fi off): https://$domain

  - Sign in on your devices: ANDROID.md, step 7.
  - Invite someone: musiplex-cloud invite   (or Settings › Account › Invite Someone)
  - Continue with Google: GOOGLE.md
  - Add a backup server (another Android device or a Linux computer): musiplex-cloud pair
  - Logs: tail $PREFIX/var/log/sv/musiplex-online/current   (and musiplex-caddy)
EOF
