#!/bin/bash
# Runs before Musiplex Online starts (3.3.6). A system update that moves Python to a new version
# (Arch and CachyOS do this) breaks Musiplex's own copy of Python, and the server then can't start.
# If that's happened, this makes the copy again. Usage: venv-check.sh /opt/musiplex
dest="${1:-/opt/musiplex}"
py="$dest/venv/bin/python"
"$py" -c "import aiohttp, mutagen" >/dev/null 2>&1 && exit 0
echo "Musiplex's copy of Python doesn't work (after a system update?). Making it again…"
rm -rf "$dest/venv"
if python3 -m venv "$dest/venv" && "$py" -m pip install --quiet --upgrade pip aiohttp mutagen </dev/null; then
  echo "Done."
else
  echo "Couldn't make it again (no internet?). It tries again at the next start."
fi
exit 0
