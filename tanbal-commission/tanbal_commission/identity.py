"""Device identity for a tanbal robot: a stable ``robot_id`` (26-char Crockford
base32 ULID, same shape as rena's) stored in ``~/.tanbal/device.json``.

Dependency-free (stdlib only) so it runs on a constrained Pi. ``register`` is
idempotent — it reuses an existing id rather than minting a new one.
"""

from __future__ import annotations

import json
import os
import time
from pathlib import Path
from typing import Optional

CROCKFORD = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"  # Crockford base32
SCHEMA_VERSION = "tanbal.device.v1"
DEVICE_PATH = Path.home() / ".tanbal" / "device.json"


def new_ulid(now_ms: Optional[int] = None, rand_bytes: Optional[bytes] = None) -> str:
    """A ULID: 48-bit millisecond timestamp + 80 random bits, Crockford base32
    (26 chars, lexicographically sortable). Args are injectable for tests."""
    ts = int(time.time() * 1000) if now_ms is None else now_ms
    rb = os.urandom(10) if rand_bytes is None else rand_bytes
    value = (ts << 80) | int.from_bytes(rb, "big")
    chars = []
    for _ in range(26):
        chars.append(CROCKFORD[value & 0x1F])
        value >>= 5
    return "".join(reversed(chars))


def load_device(path: Path = DEVICE_PATH) -> Optional[dict]:
    p = Path(path)
    if not p.is_file():
        return None
    return json.loads(p.read_text())


def register(path: Path = DEVICE_PATH, *, now_ms: Optional[int] = None,
             rand_bytes: Optional[bytes] = None) -> dict:
    """Ensure this robot has a device.json. Idempotent: reuse an existing
    ``robot_id``, else mint a new ULID and persist it."""
    existing = load_device(path)
    if existing and existing.get("robot_id"):
        return existing
    device = {
        "schema_version": SCHEMA_VERSION,
        "robot_id": new_ulid(now_ms=now_ms, rand_bytes=rand_bytes),
    }
    p = Path(path)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text(json.dumps(device, indent=2) + "\n")
    return device
