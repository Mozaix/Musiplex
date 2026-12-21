#!/bin/bash
# Gives this Linux server its own HTTPS certificate for your DuckDNS name (3.3.7), so a backup can
# serve without ever getting a copy from the first server, and keeps it renewed.
#
# It uses Let's Encrypt with DuckDNS's TXT record (the "DNS challenge"): no router change, no other
# server needed. It reuses the DuckDNS name and token this server's setup saved.
# Using it agrees to Let's Encrypt's subscriber agreement: https://letsencrypt.org/repository/
#
#   sudo bash own-cert.sh            get the certificate, put it where Musiplex Online uses it, renew it
#   sudo bash own-cert.sh --test     a dry run against Let's Encrypt's test server: changes nothing
set -euo pipefail

conf=/etc/musiplex-online
data=/var/lib/musiplex-cloud
tls="$data/.pair/tls"                 # where the backup keeps its certificate (musiplex_pair.py)
home=/var/lib/musiplex-acme           # acme.sh's own files (its account, and the certificate)
test=""
[[ "${1:-}" = "--test" ]] && test=1

say() { printf '\n== %s\n' "$*"; }
die() { printf '\nStopped: %s\n' "$*" >&2; exit 1; }

[[ "$(id -u)" = 0 ]] || die "Run it with sudo:  sudo bash $0 ${1:-}"
[[ -f "$conf/domain" ]] || die "This computer isn't set up as a Musiplex Online server yet (no $conf/domain)."
domain="$(cat "$conf/domain")"
[[ "$domain" == *.duckdns.org ]] || die "This only works for a DuckDNS address, and this server's is $domain."

# The DuckDNS token: from the setup's settings, or typed here (it isn't shown or saved anywhere else).
token=""
[[ -f "$conf/duckdns" ]] && token="$(sed -n 's/.*[?&]token=\([0-9a-fA-F-]*\).*/\1/p' "$conf/duckdns" | head -1)"
if [[ -z "$token" ]]; then
  echo "Your DuckDNS token is at the top of https://www.duckdns.org once you sign in."
  read -rsp "Paste your DuckDNS token (it won't show): " token </dev/tty; echo
fi
[[ "$token" =~ ^[0-9a-fA-F-]{36}$ ]] || die "That doesn't look like a DuckDNS token (36 letters, numbers and dashes)."

say "Installing acme.sh (gets certificates from Let's Encrypt)"
acme="$(command -v acme.sh || true)"
if [[ -z "$acme" ]]; then
  if command -v pacman >/dev/null; then
    # Arch installs new packages only on an up-to-date system (an old package list asks the mirrors
    # for files they no longer have): if that fails, bring the system up to date first.
    pacman -S --needed --noconfirm acme.sh </dev/null >/dev/null 2>&1 || {
      echo "Updating the system first (Arch and CachyOS need that before they install something new)…"
      pacman -Syu --needed --noconfirm acme.sh </dev/null; }
  elif command -v apt-get >/dev/null; then apt-get install -y -qq acme.sh </dev/null >/dev/null
  elif command -v dnf >/dev/null; then dnf install -y -q acme.sh </dev/null >/dev/null
  fi
  acme="$(command -v acme.sh || true)"
fi
[[ -n "$acme" ]] || die "Couldn't install acme.sh with this computer's package manager."

mkdir -p "$home"
chmod 700 "$home"
export DuckDNS_Token="$token"

if [[ -n "$test" ]]; then
  say "Dry run: asking Let's Encrypt's TEST server for a certificate for $domain"
  t="$(mktemp -d)"
  trap 'rm -rf "$t"' EXIT
  "$acme" --home "$t" --issue --server letsencrypt_test --dns dns_duckdns -d "$domain" --keylength ec-384 ||
    die "The test didn't get a certificate (see the lines above). Nothing was changed."
  echo
  echo "It works: Let's Encrypt checked DuckDNS and gave a (test) certificate. Nothing on this server"
  echo "was changed. Run it again without --test for the real one."
  exit 0
fi

say "Asking Let's Encrypt for a certificate for $domain (a minute or two)"
rc=0
"$acme" --home "$home" --issue --server letsencrypt --dns dns_duckdns -d "$domain" --keylength ec-384 || rc=$?
case "$rc" in
  0) echo "Got it." ;;
  2) echo "This server already has a certificate that's still good." ;;
  *) die "Let's Encrypt didn't give a certificate (see the lines above)." ;;
esac

say "Putting it where Musiplex Online uses it"
mkdir -p "$tls"
chown musiplex:musiplex "$data/.pair" "$tls" 2>/dev/null || true
chmod 700 "$tls"
reload="chown musiplex:musiplex $tls/cert.pem $tls/key.pem && chmod 600 $tls/cert.pem $tls/key.pem && systemctl try-restart musiplex-cloud"
"$acme" --home "$home" --install-cert -d "$domain" --ecc \
  --key-file "$tls/key.pem" --fullchain-file "$tls/cert.pem" --reloadcmd "$reload"

say "Renewing it by itself (checked every day; it's renewed about a month before it runs out)"
cat > /etc/systemd/system/musiplex-cert.service <<EOF
[Unit]
Description=Musiplex Online: renew this server's own HTTPS certificate
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=$acme --cron --home $home
EOF
cat > /etc/systemd/system/musiplex-cert.timer <<'EOF'
[Unit]
Description=Musiplex Online: renew this server's own HTTPS certificate

[Timer]
OnCalendar=daily
RandomizedDelaySec=3h
Persistent=true

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now musiplex-cert.timer >/dev/null

port="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("https_port") or "")' "$data/node.json" 2>/dev/null || true)"
echo
echo "Done. Musiplex Online restarted with its own certificate."
if [[ -n "$port" ]]; then
  echo "In a few seconds this backup answers on port $port. Check:  journalctl -u musiplex-cloud -n 5"
  echo "(it says \"Backup server: HTTPS on port $port\")."
fi
