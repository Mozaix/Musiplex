#!/usr/bin/env bash
# Makes the Linux server downloads, which set up a Musiplex Online server on a Linux computer at home:
#
#   dist/Musiplex-VERSION-Linux-Server.tar.gz   for a computer with a screen: unpack it and double-click
#                                               "Set Up Musiplex Server" (the Musiplex Server app asks
#                                               the questions in a window)
#   dist/Musiplex-VERSION-Linux-Server.run      one file, for a terminal (and a computer with no screen,
#                                               like a Raspberry Pi):  bash Musiplex-*-Linux-Server.run
#
#   bash Linux/cloud/make-server-installer.sh 3.3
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
# Started from the desktop (the "Set Up Musiplex Server" icon), it opens the Musiplex Server app,
# which asks the questions in a window. In a terminal, it asks them there (--terminal forces that).
# Either way the computer asks for your password once, to install the service.
set -e
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
line="$(awk '/^__PAYLOAD__$/ { print NR + 1; exit }' "$0")"
tail -n +"$line" "$0" | tar -xz -C "$tmp"
chmod -R a+rX "$tmp"
if [ "${1:-}" != --terminal ] && [ ! -t 0 ] && { [ -n "${DISPLAY:-}" ] || [ -n "${WAYLAND_DISPLAY:-}" ]; }; then
  if command -v python3 >/dev/null; then
    python3 "$tmp/Musiplex/Linux/cloud/server_app.py" --source "$tmp/Musiplex"
    exit $?
  fi
  # No Python yet (a very small Arch install): the questions in a terminal window instead.
  self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  for t in konsole gnome-terminal kgx xfce4-terminal mate-terminal lxterminal alacritty kitty xterm; do
    command -v "$t" >/dev/null || continue
    case "$t" in
      gnome-terminal|kgx) exec "$t" -- bash "$self" --terminal ;;
      *) exec "$t" -e bash "$self" --terminal ;;
    esac
  done
fi
echo "Musiplex Online server for Linux"
code=0
if [ "$(id -u)" -ne 0 ]; then
  echo "It needs your password once, to install the service."
  sudo MUSIPLEX_SETUP_TEST="${MUSIPLEX_SETUP_TEST:-}" bash "$tmp/Musiplex/Linux/cloud/setup-linux.sh" || code=$?
else
  bash "$tmp/Musiplex/Linux/cloud/setup-linux.sh" || code=$?
fi
[ "${1:-}" = --terminal ] && { echo; read -rp "Press Enter to close this window. " _ || true; }
exit $code
__PAYLOAD__
HEAD
cat "$work/payload.tgz" >> "$out"
chmod 755 "$out"

# The desktop download: a folder with the icon to double-click (the tar keeps it runnable).
folder="Musiplex Server $version"
mkdir -p "$work/tar/$folder"
cp "$out" "$work/tar/$folder/musiplex-server.run"
cat > "$work/tar/$folder/Set Up Musiplex Server.desktop" <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Set Up Musiplex Server
Comment=Turn this computer into your Musiplex Online server (or update it)
Exec=sh -c 'cd "$(dirname "$0")" && exec bash ./musiplex-server.run' %k
Icon=network-server
Terminal=false
DESKTOP
cat > "$work/tar/$folder/READ ME.txt" <<'TXT'
Musiplex Server for Linux

Double-click "Set Up Musiplex Server". A window opens and asks a few questions; your computer
asks for your password once, to install the server. After that, "Musiplex Server" is in your
app menu (search for it), and the server keeps running in the background, even after a restart.

If double-clicking only shows text (some desktops don't run icons from a download), open a
terminal in this folder and type:   bash musiplex-server.run

Running it again later updates Musiplex. Your accounts, songs and settings stay.
TXT
chmod 755 "$work/tar/$folder/Set Up Musiplex Server.desktop" "$work/tar/$folder/musiplex-server.run"
chmod 644 "$work/tar/$folder/READ ME.txt"
tar -C "$work/tar" --owner=0 --group=0 -czf "$root/dist/Musiplex-$version-Linux-Server.tar.gz" "$folder" 2>/dev/null ||
  tar -C "$work/tar" -czf "$root/dist/Musiplex-$version-Linux-Server.tar.gz" "$folder"
echo "$out"
echo "$root/dist/Musiplex-$version-Linux-Server.tar.gz"
