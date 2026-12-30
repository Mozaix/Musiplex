#!/bin/bash
# Caddy for the Mac (HTTPS for Musiplex Server), from Caddy's own GitHub releases, checked against its
# published SHA-512 checksums. Used by the GitHub builds:  bash Mac/get-caddy.sh FOLDER [arm64|amd64]
set -euo pipefail
dest="${1:?usage: get-caddy.sh FOLDER [arm64|amd64]}"
arch="${2:-$([ "$(uname -m)" = arm64 ] && echo arm64 || echo amd64)}"
auth=(); [ -n "${GH_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $GH_TOKEN")
v="$(curl -fsSL ${auth[@]+"${auth[@]}"} https://api.github.com/repos/caddyserver/caddy/releases/latest | sed -nE 's/.*"tag_name": *"v([^"]+)".*/\1/p' | head -n 1)"
[ -n "$v" ] || { echo "Couldn't find Caddy's newest version."; exit 1; }
file="caddy_${v}_mac_${arch}.tar.gz"
from="https://github.com/caddyserver/caddy/releases/download/v$v"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/$file" "$from/$file"
curl -fsSL -o "$tmp/sums.txt" "$from/caddy_${v}_checksums.txt"
(cd "$tmp" && grep "  $file\$" sums.txt > want.txt && shasum -a 512 -c want.txt)
mkdir -p "$dest"
tar -xzf "$tmp/$file" -C "$tmp" caddy
install -m 755 "$tmp/caddy" "$dest/caddy"
echo "Caddy $v (checksum ok) -> $dest"
