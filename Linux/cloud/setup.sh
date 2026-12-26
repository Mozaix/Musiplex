#!/usr/bin/env bash
# Musiplex Online: sets up an always-on Musiplex server with sign-in on an Ubuntu machine
# (made for Oracle Cloud's Always Free server; any Ubuntu 22.04+ with a public address works).
#
#   sudo bash setup.sh                       uses a free name like 1-2-3-4.sslip.io
#   sudo bash setup.sh music.example.com     uses your own name (point it at this server first)
#
# Run it again at any time to update Musiplex; your accounts and songs stay.
# See README.md next to this file for the whole walk-through.
set -euo pipefail

if [[ $EUID -ne 0 ]]; then echo "Run it with sudo: sudo bash $0 $*"; exit 1; fi
here="$(cd "$(dirname "$0")" && pwd)"
src="$(cd "$here/../.." && pwd)"
dest=/opt/musiplex
data=/var/lib/musiplex-cloud
port=8780

domain="${1:-}"
if [[ -z "$domain" ]]; then
  ip="$(curl -fsS --max-time 8 https://api.ipify.org || curl -fsS --max-time 8 https://ifconfig.me || true)"
  if [[ ! "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Couldn't find this server's public address. Run it with a name: sudo bash $0 music.example.com"; exit 1
  fi
  domain="${ip//./-}.sslip.io"
fi
echo "==> Musiplex Online at https://$domain"

echo "==> Installing what it needs (Python, Caddy for HTTPS)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq python3 python3-venv curl debian-keyring debian-archive-keyring apt-transport-https gnupg iptables-persistent >/dev/null
if ! command -v caddy >/dev/null; then
  curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -1sLf https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt > /etc/apt/sources.list.d/caddy-stable.list
  apt-get update -qq
  apt-get install -y -qq caddy >/dev/null
fi

echo "==> Copying Musiplex to $dest"
id musiplex >/dev/null 2>&1 || useradd --system --home-dir "$data" --shell /usr/sbin/nologin musiplex
mkdir -p "$dest" "$data"
rm -rf "$dest/Linux" "$dest/Client"
cp -r "$src/Linux" "$src/Client" "$dest/"
[[ -x "$dest/venv/bin/python" ]] || python3 -m venv "$dest/venv"
"$dest/venv/bin/pip" install --quiet --upgrade pip
"$dest/venv/bin/pip" install --quiet aiohttp mutagen
chown -R musiplex:musiplex "$data"
chmod 700 "$data"

cat > /usr/local/bin/musiplex-cloud <<EOF
#!/bin/sh
# Accounts and invites: musiplex-cloud adduser NAME | invite | passwd NAME | deluser NAME | users
#                       | email NAME EMAIL | google (Continue with Google) | address
exec sudo -u musiplex MUSIPLEX_CLOUD_DATA=$data $dest/venv/bin/python $dest/Linux/cloud/musiplex_cloud.py --data $data "\$@"
EOF
chmod 755 /usr/local/bin/musiplex-cloud

cat > /etc/systemd/system/musiplex-cloud.service <<EOF
[Unit]
Description=Musiplex Online
After=network-online.target
Wants=network-online.target

[Service]
User=musiplex
Environment=MUSIPLEX_CLOUD_DATA=$data
ExecStart=$dest/venv/bin/python $dest/Linux/cloud/musiplex_cloud.py --data $data --port $port serve
Restart=always
RestartSec=3
NoNewPrivileges=true
ProtectSystem=strict
ReadWritePaths=$data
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

echo "==> HTTPS (Caddy gets a free certificate for $domain)"
cat > /etc/caddy/Caddyfile <<EOF
{
	servers {
		protocols h1 h2
		timeouts {
			read_header 15s
			idle 5m
		}
	}
}

$domain {
	header Strict-Transport-Security "max-age=31536000"
	reverse_proxy 127.0.0.1:$port {
		flush_interval -1
	}
}
EOF

echo "==> Opening ports 80 and 443 on this machine's firewall"
for p in 80 443; do
  if ! iptables -C INPUT -p tcp --dport $p -m state --state NEW -j ACCEPT 2>/dev/null; then
    # Oracle's Ubuntu ends the list with "reject everything else": go just before that line.
    n="$(iptables -L INPUT --line-numbers -n | awk '/REJECT/ {print $1; exit}')"
    if [[ -n "$n" ]]; then iptables -I INPUT "$n" -p tcp --dport $p -m state --state NEW -j ACCEPT
    else iptables -A INPUT -p tcp --dport $p -m state --state NEW -j ACCEPT; fi
  fi
done
netfilter-persistent save >/dev/null 2>&1 || true

echo "==> Blocking every other port from the internet (SSH stays open)"
bash "$dest/Linux/cloud/guard.sh" "$dest" ssh 80 443 || true

musiplex-cloud address "https://$domain" >/dev/null
systemctl daemon-reload
systemctl enable --now musiplex-cloud >/dev/null
systemctl restart musiplex-cloud
systemctl reload caddy 2>/dev/null || systemctl restart caddy

if ! grep -q '"owner": true' "$data/accounts.json" 2>/dev/null; then
  echo
  echo "==> Make your own account (you'll be the owner, who can invite others)"
  read -rp "Your name (lowercase letters/numbers): " owner
  musiplex-cloud adduser "$owner"
fi

echo
echo "Done. Musiplex Online is at:  https://$domain"
echo "  - Open it in any browser, or type $domain in Musiplex's connection settings on your phone."
echo "  - On your Mac: Settings › Musiplex Online › Sign In, then Send My Library."
echo "  - Invite someone: musiplex-cloud invite   (or Settings › Account › Invite Someone)"
echo "  - Continue with Google: musiplex-cloud google   (see GOOGLE.md next to this script)"
echo "If the address doesn't open yet, check that ports 80 and 443 are open in Oracle's"
echo "Security List (README.md, step 3). The HTTPS certificate arrives within a minute of that."
