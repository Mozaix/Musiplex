"""Pairing codes for a backup server (3.3.5): 16 characters, like 7K3Q-D2XM-9APB-40RT.

No letter O, I, L or U, so a round character is always the number zero and a stick is always one
(typing O, I or L still works). The code holds the last part of the main server's home-network
address (the backup is on the same network), its port, a one-time secret and a check, so a typo
says "typo" instead of "wrong code".

Codes from before 3.3.5 (7 groups, like ABCD-EFGH-IJKL-MNOP-QRST-UVWX-YZ) still work.
Only the standard library: the Musiplex Server app uses it before anything is installed.
"""
from __future__ import annotations

import base64
import hashlib
import ipaddress

ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
SAME = {"O": "0", "I": "1", "L": "1"}
LENGTH = 16
NOTE = "There's no letter O in it: every round character is the number zero."


def _check(payload: bytes) -> int:
    return hashlib.sha256(b"musiplex-pair" + payload).digest()[0]


def make(ip: str, port: int, secret: bytes) -> str:
    """ip: the main server's home-network address; secret: 6 random bytes."""
    payload = ipaddress.IPv4Address(ip).packed[3:] + int(port).to_bytes(2, "big") + secret
    n = int.from_bytes(payload + bytes([_check(payload)]), "big")
    text = "".join(ALPHABET[(n >> (5 * i)) & 31] for i in reversed(range(LENGTH)))
    return "-".join(text[i:i + 4] for i in range(0, LENGTH, 4))


def _letters(typed: str) -> str:
    return "".join(ch for ch in str(typed).upper() if ch.isalnum())


def _legacy(text: str) -> bytes | None:
    text = text.replace("0", "O").replace("1", "I").replace("8", "B")
    try:
        raw = base64.b32decode(text + "=" * (-len(text) % 8))
    except ValueError:
        return None
    return raw if len(raw) == 16 else None


def _new(text: str) -> bytes | None:
    """The 9 bytes inside a new code; raises ValueError on a typo."""
    text = "".join(SAME.get(ch, ch) for ch in text)
    if len(text) != LENGTH:
        return None
    if any(ch not in ALPHABET for ch in text):
        bad = next(ch for ch in text if ch not in ALPHABET)
        raise ValueError(f"There's no {bad} in a pairing code. Check it against your first server's screen.")
    n = 0
    for ch in text:
        n = n * 32 + ALPHABET.index(ch)
    raw = n.to_bytes(10, "big")
    if _check(raw[:9]) != raw[9]:
        raise ValueError("There's a typo in the pairing code. Check it against your first server's screen.")
    return raw[:9]


def tidy(typed: str) -> str | None:
    """The code as typed, tidied (dashes, capitals, O for zero), or None if it isn't a whole code.
    Raises ValueError for a typo."""
    text = _letters(typed)
    if _legacy(text):
        return "-".join(text[i:i + 4] for i in range(0, len(text), 4))
    raw = _new(text)
    if raw is None:
        return None
    text = "".join(SAME.get(ch, ch) for ch in text)
    return "-".join(text[i:i + 4] for i in range(0, LENGTH, 4))


def read(typed: str, here: str | None) -> tuple[str, int, str]:
    """(main server's address, port, one-time secret as hex). here: this device's home-network address."""
    text = _letters(typed)
    raw = _legacy(text)
    if raw:
        return str(ipaddress.IPv4Address(raw[:4])), int.from_bytes(raw[4:6], "big"), raw[6:].hex()
    raw = _new(text)
    if raw is None:
        raise ValueError("That code isn't complete. It's 16 letters and numbers, like 7K3Q-D2XM-9APB-40RT.")
    if not here:
        raise ValueError("Couldn't find this device's home-network address. Is it connected to your Wi-Fi or router?")
    ip = ipaddress.IPv4Address(ipaddress.IPv4Address(here).packed[:3] + raw[:1])
    return str(ip), int.from_bytes(raw[1:3], "big"), raw[3:].hex()
