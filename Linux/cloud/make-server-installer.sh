#!/usr/bin/env bash
# Makes Musiplex-VERSION-Linux-Server.run: one file to download that sets up a Musiplex Online
# server on a Linux computer at home (it unpacks itself and runs setup-linux.sh).
#
#   bash Linux/cloud/make-server-installer.sh 3.2      → dist/Musiplex-3.2-Linux-Server.run
set -euo pipefail
version="${1:?usage: make-server-installer.sh VERSION}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
out="$root/dist/Musiplex-$version-Linux-Server.run"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

mkdir -p "$work/Musiplex" "$root/dist"
cp -R "$root/Linux" "$root/Client" "$work/Musiplex/"
find "$work/Musiplex" -name __pycache__ -prune -exec rm -rf {} +
tar -C "$work" -czf "$work/payload.tgz" Musiplex

cat > "$out" <<'HEAD'
#!/usr/bin/env bash
# Musiplex Online server for Linux (Debian, Ubuntu, Mint, Raspberry Pi OS, Arch, CachyOS, Manjaro, Fedora).
# Turns this computer into your own always-on Musiplex server, like an Android device at home.
#
#   bash Musiplex-*-Linux-Server.run      (in a terminal; double-clicking only opens it as text)
#
# It asks for your password once (to install the service), then walks you through the rest:
# your free DuckDNS address, your account, and what to set on your router.
set -e
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
line="$(awk '/^__PAYLOAD__$/ { print NR + 1; exit }' "$0")"
tail -n +"$line" "$0" | tar -xz -C "$tmp"
chmod -R a+rX "$tmp"
echo "Musiplex Online server for Linux"
if [ "$(id -u)" -ne 0 ]; then
  echo "It needs your password once, to install the service."
  sudo MUSIPLEX_SETUP_TEST="${MUSIPLEX_SETUP_TEST:-}" bash "$tmp/Musiplex/Linux/cloud/setup-linux.sh"
else
  bash "$tmp/Musiplex/Linux/cloud/setup-linux.sh"
fi
exit $?
__PAYLOAD__
HEAD
cat "$work/payload.tgz" >> "$out"
chmod 755 "$out"
echo "$out"
