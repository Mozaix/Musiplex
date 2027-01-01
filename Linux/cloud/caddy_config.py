#!/usr/bin/env python3
"""Writes the HTTPS settings (Caddy's) for a Musiplex Online server. Every setup uses this one: Linux at home,
a rented server, Android, and the Windows and Mac server app.

    caddy_config.py CADDYFILE DOMAIN [--http 80] [--https 443] [--port 8780] [--caddy caddy] [--tls12] [--test]

It shows what changes, keeps the settings from before next to the new ones (CADDYFILE.before), and has Caddy
check the new ones first. A Caddy too old for one of the finer limits gets settings without those."""
from __future__ import annotations

import argparse
import difflib
import os
import subprocess
import sys
from pathlib import Path


def caddyfile(domain: str, http: int = 80, https: int = 443, port: int = 8780, tls12: bool = False, test: bool = False,
              finer: bool = True) -> str:
    """HTTPS only, TLS 1.3 (1.2 too with `tls12`: Android 8 and 9 have nothing newer). Slow or endless requests are
    cut off, though not songs on their way: those take as long as they take. Caddy's own remote control is off."""
    finer_limits = "\t\tmax_header_size 64KiB\n" if finer else ""
    body = "\t\t\tread_body 1h\n" if finer else ""
    # Sign-in keys of apps from before 4.4.1 are in the address: if Caddy writes an error down, not those.
    log = """	log {
		format filter {
			fields {
				request>uri query {
					replace t hidden
					replace token hidden
				}
			}
			wrap console
		}
	}
""" if finer else ""
    return f"""{{
	http_port {http}
	https_port {https}
	admin off
	default_sni {domain}
{chr(9) + "local_certs" + chr(10) + chr(9) + "skip_install_trust" + chr(10) if test else ""}{log}	servers {{
		protocols h1 h2
{finer_limits}		timeouts {{
			read_header 15s
{body}			idle 5m
		}}
	}}
}}

http://{domain} {{
	redir https://{domain}{{uri}} permanent
}}

{domain} {{
	tls {{
		protocols {"tls1.2" if tls12 else "tls1.3"}
	}}
	header Strict-Transport-Security "max-age=31536000"
	reverse_proxy 127.0.0.1:{port} {{
		flush_interval -1
	}}
}}
"""


def fine(caddy: str, file: Path) -> bool:
    try:
        return subprocess.run([caddy, "validate", "--config", str(file), "--adapter", "caddyfile"], capture_output=True,
                              timeout=60, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0) if os.name == "nt" else 0).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def put(file: Path, caddy: str | None, say=print, **how) -> bool:
    """True: the settings are in place (or were already). False: Caddy didn't take any of them, and nothing changed."""
    old = file.read_text(encoding="utf-8") if file.exists() else ""
    new = file.with_name(file.name + ".new")
    for finer in (True, False):
        text = caddyfile(finer=finer, **how)
        new.write_text(text, encoding="utf-8")
        if not caddy or fine(caddy, new):
            break
    else:
        new.unlink()
        return False
    if not finer:
        say("This Caddy is an older one: a few limits are left out. Update Caddy and run the setup again to have them.")
    if text == old:
        new.unlink()
        return True
    if old:
        say("What changes in the HTTPS settings (the old ones stay in " + file.name + ".before):")
        for line in difflib.unified_diff(old.splitlines(), text.splitlines(), "before", "now", lineterm="", n=1):
            say("  " + line.replace("\t", "  "))
        file.with_name(file.name + ".before").write_text(old, encoding="utf-8")
    new.replace(file)
    return True


def main():
    p = argparse.ArgumentParser(description="Musiplex Online's HTTPS settings")
    p.add_argument("file", type=Path)
    p.add_argument("domain")
    p.add_argument("--http", type=int, default=80)
    p.add_argument("--https", type=int, default=443)
    p.add_argument("--port", type=int, default=8780)
    p.add_argument("--caddy", default="caddy")
    p.add_argument("--tls12", action="store_true")
    p.add_argument("--test", action="store_true")
    a = p.parse_args()
    if not put(a.file, a.caddy, domain=a.domain, http=a.http, https=a.https, port=a.port, tls12=a.tls12, test=a.test):
        sys.exit(f"Caddy didn't like its settings, so they're as they were. See why: {a.caddy} validate --config {a.file} --adapter caddyfile")


if __name__ == "__main__":
    main()
