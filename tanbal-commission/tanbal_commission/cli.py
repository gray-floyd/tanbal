"""tanbal-commission CLI. Runs on the robot. `register` mints/stores the
robot_id; `show` prints it. Stdlib argparse only — no deps to install on the Pi.

Extend later with more commissioning steps (cameras, calibration, etc.).
"""

from __future__ import annotations

import argparse
import json
import sys
from typing import Optional, Sequence

from . import identity


def _register(_args) -> int:
    device = identity.register()
    print(f"robot_id: {device['robot_id']}")
    print(f"stored at: {identity.DEVICE_PATH}")
    return 0


def _show(_args) -> int:
    device = identity.load_device()
    if not device:
        print("not commissioned — run: tanbal-commission register", file=sys.stderr)
        return 1
    print(json.dumps(device, indent=2))
    return 0


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        prog="tanbal-commission",
        description="Commission a tanbal robot (assign its stable robot_id).",
    )
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("register", help="mint + store a unique robot_id (idempotent)"
                   ).set_defaults(func=_register)
    sub.add_parser("show", help="print this robot's device.json"
                   ).set_defaults(func=_show)
    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
