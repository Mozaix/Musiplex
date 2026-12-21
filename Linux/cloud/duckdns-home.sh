#!/bin/sh
# Points the DuckDNS name at this home's internet address (3.3.6): only while this server is on the
# home network. Before, a phone server taken outside moved the address to its mobile data, and
# then the backup at home couldn't be reached either.
# Usage: duckdns-home.sh CONFIG_FOLDER PYTHON  (the folder has "duckdns" and, from the setup, "home-net")
conf="$1"; py="${2:-python3}"
home="$(cat "$conf/home-net" 2>/dev/null)"
now="$("$py" - <<'PY'
import ipaddress, socket
try:
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.connect(("192.0.2.1", 9))
        ip = s.getsockname()[0]
    print(".".join(ip.split(".")[:3]) if ipaddress.IPv4Address(ip).is_private else "")
except OSError:
    print("")
PY
)"
if [ -n "$home" ] && [ "$now" != "$home" ]; then
  echo "Not at home (network ${now:-none}, home is $home.x): leaving the address alone."
  exit 0
fi
curl -fsS --max-time 30 -K "$conf/duckdns"; echo
