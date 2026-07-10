"""tanbal-dev deploy spec: build on the Mac, ship the artifact to the robot.

Its own small schema (tanbal builds locally and transfers a binary — the inverse
of renadev's push-then-build), but it reuses renadev.core for fleet/endpoint
resolution, ssh, and remote exec.
"""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Any

import yaml


class ConfigError(Exception):
    """Raised when deploy.yaml is missing or invalid."""


@dataclass(frozen=True)
class TanbalConfig:
    remote_root: str        # base dir on the robot (e.g. ~/tanbal)
    build_command: str      # run on the laptop; produces the artifact
    artifact_local: str     # path (relative to repo root) of the built artifact
    artifact_remote: str    # destination path relative to remote_root
    restart_command: str    # run on the robot after the artifact lands ("" = skip)

    @classmethod
    def from_dict(cls, data: Any) -> "TanbalConfig":
        if not isinstance(data, dict):
            raise ConfigError("config must be a mapping at the top level")

        def required(key: str) -> str:
            value = data.get(key)
            if not value:
                raise ConfigError(f"`{key}` is required")
            return str(value)

        artifact = data.get("artifact")
        if not isinstance(artifact, dict) or not artifact.get("local") or not artifact.get("remote"):
            raise ConfigError("`artifact.local` and `artifact.remote` are required")

        return cls(
            remote_root=required("remote_root"),
            build_command=required("build_command"),
            artifact_local=str(artifact["local"]),
            artifact_remote=str(artifact["remote"]),
            restart_command=str(data.get("restart_command", "")),
        )


def load_config(path) -> TanbalConfig:
    p = Path(path)
    if not p.is_file():
        raise ConfigError(f"config file not found: {p}")
    return TanbalConfig.from_dict(yaml.safe_load(p.read_text()) or {})
