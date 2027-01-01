#!/usr/bin/env bash
# Sets up the guard (4.1, firewall.py): from the internet, only Musiplex's own ports can be reached.
# The setups run it (setup-linux.sh at home, setup.sh on a rented server); as root:
#   guard.sh /opt/musiplex [ssh] PORT…      ssh: keep remote sign-in open (a rented server)
dest="$1"; shift
if ! command -v nft >/dev/null; then
  if command -v apt-get >/dev/null; then DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nftables </dev/null >/dev/null
  elif command -v pacman >/dev/null; then pacman -S --needed --noconfirm nftables </dev/null >/dev/null 2>&1
  elif command -v dnf >/dev/null; then dnf install -y -q nftables </dev/null >/dev/null; fi
fi
cat > /usr/local/bin/musiplex-firewall <<EOF
#!/bin/sh
# From the internet, only Musiplex's ports: musiplex-firewall status | on | off | open PORT | close PORT | ssh off
[ "\$(id -u)" = 0 ] || exec sudo "\$0" "\$@"
exec $(command -v python3) -I $dest/Linux/cloud/firewall.py "\$@"
EOF
chmod 755 /usr/local/bin/musiplex-firewall
cat > /usr/local/bin/musiplex-harden <<EOF
#!/bin/sh
# Harder to get into (4.4.1): musiplex-harden (shows, changes nothing) | apply (asks about each part) | undo
[ "\$(id -u)" = 0 ] || exec sudo "\$0" "\$@"
exec $(command -v python3) -I $dest/Linux/cloud/harden.py "\$@"
EOF
chmod 755 /usr/local/bin/musiplex-harden
cat > /etc/systemd/system/musiplex-firewall.service <<EOF
[Unit]
Description=Musiplex Online: block unused ports from the internet
After=nftables.service ufw.service firewalld.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/musiplex-firewall apply
EOF
# Again every few minutes: the home's IPv6 network can change, and other tools can clear the rules.
cat > /etc/systemd/system/musiplex-firewall.timer <<'EOF'
[Unit]
Description=Musiplex Online: keep unused ports blocked

[Timer]
OnActiveSec=5min
OnBootSec=5
OnUnitActiveSec=5min
AccuracySec=5s

[Install]
WantedBy=timers.target
EOF
/usr/local/bin/musiplex-firewall setup "$@" || echo "Musiplex works without it. To try again: sudo musiplex-firewall on"
systemctl daemon-reload
systemctl enable --now musiplex-firewall.timer >/dev/null 2>&1 || true
