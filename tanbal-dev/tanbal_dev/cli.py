"""tanbal-dev CLI — build tanbal on the Mac and deploy to the robot.

Reuses renadev.core for the shared engine (fleet/endpoint resolution, ssh,
remote exec); the tanbal-specific pipeline (local cross-build -> push binary ->
restart service) lives here.
"""

import os
import sys
from pathlib import Path
from typing import List, Optional

import typer

from renadev.core import fleet, remote, ssh
from renadev.core.fleet import Endpoint, FleetError
from renadev.core.runner import CommandError, SubprocessRunner

from .config import ConfigError, TanbalConfig, load_config

app = typer.Typer(
    add_completion=False,
    help="Build tanbal on the Mac and deploy to the robot.",
    no_args_is_help=True,
)

ConfigOpt = typer.Option(None, "--config", "-c",
                         help="Base dir with deploy.yaml + robots.yaml "
                              "(default: the tanbal-dev checkout)")
RobotOpt = typer.Option(None, "--robot", help="Target robot_id (or unique prefix)")


def _err(msg: str, code: int = 1) -> "typer.Exit":
    typer.secho(msg, fg=typer.colors.RED, err=True)
    return typer.Exit(code)


def _cfgdir(opt: Optional[str]) -> Path:
    env = os.environ.get("TANBALDEV_HOME")
    if opt:
        return Path(opt).expanduser()
    if env:
        return Path(env).expanduser()
    return Path(__file__).resolve().parent.parent


def _load(cfgdir: Path) -> TanbalConfig:
    try:
        return load_config(cfgdir / "deploy.yaml")
    except ConfigError as exc:
        raise _err(f"config error: {exc}", code=2)


def _resolve(cfgdir: Path, robot_opt: Optional[str]) -> Endpoint:
    try:
        reg = fleet.load_robots(cfgdir / "robots.yaml")
        ids = list(reg.keys())
        key = robot_opt or (ids[0] if len(ids) == 1 else None)
        if not key:
            raise _err("multiple robots in registry — pass --robot")
        robot = fleet.find_robot(reg, key)
        ep = fleet.resolve_endpoint(robot)
    except FleetError as exc:
        raise _err(f"fleet error: {exc}")
    typer.echo(f"→ {robot.robot_id} via {ep.kind} ({ep.target}:{ep.port})")
    return ep


def _run(runner: SubprocessRunner, argv, what: str) -> None:
    if runner.run(argv).returncode != 0:
        raise _err(f"{what} failed")


@app.command()
def build(config: Optional[str] = ConfigOpt):
    """Cross-build the binary on the Mac (no deploy)."""
    cfgdir = _cfgdir(config)
    cfg = _load(cfgdir)
    os.chdir(cfgdir.parent)
    typer.echo(f"[build] {cfg.build_command}")
    _run(SubprocessRunner(), ["bash", "-c", cfg.build_command], "build")
    typer.secho("build ok.", fg=typer.colors.GREEN)


@app.command()
def deploy(config: Optional[str] = ConfigOpt, robot: Optional[str] = RobotOpt,
           skip_build: bool = typer.Option(False, "--skip-build",
                                            help="Push the existing artifact without rebuilding")):
    """Build on the Mac, push the binary to the robot, restart the service."""
    cfgdir = _cfgdir(config)
    cfg = _load(cfgdir)
    root = cfgdir.parent
    ep = _resolve(cfgdir, robot)
    os.chdir(root)
    run = SubprocessRunner()

    if not skip_build:
        typer.echo(f"[build] {cfg.build_command}")
        _run(run, ["bash", "-c", cfg.build_command], "build")

    try:
        remote.ensure_auth(ep, run, interactive=sys.stdin.isatty())
    except remote.SetupRequired as exc:
        raise _err(str(exc))

    local = str(root / cfg.artifact_local)
    if not Path(local).is_file():
        raise _err(f"artifact not found: {local} (run a build first?)")
    dest = f"{ep.target}:{cfg.remote_root.rstrip('/')}/{cfg.artifact_remote}"
    typer.echo(f"[push] {cfg.artifact_local} -> {dest}")
    _run(run, ["rsync", "-a", "-e", ssh.rsync_ssh(ep), local, dest], "push")

    if cfg.restart_command:
        typer.echo(f"[restart] {cfg.restart_command}")
        _run(run, ssh.remote_exec_cmd(ep, cfg.restart_command), "restart")

    typer.secho(f"deployed to {ep.kind} ({ep.target}).", fg=typer.colors.GREEN)


@app.command()
def setup(config: Optional[str] = ConfigOpt, robot: Optional[str] = RobotOpt):
    """Set up passwordless SSH to the robot."""
    cfgdir = _cfgdir(config)
    ep = _resolve(cfgdir, robot)
    run = SubprocessRunner()
    try:
        remote.ensure_auth(ep, run, interactive=True)
    except CommandError as exc:
        raise _err(str(exc))
    if not ssh.is_passwordless(ep, run):
        raise _err("setup ran but passwordless login still fails.")
    typer.secho("passwordless SSH ready.", fg=typer.colors.GREEN)


@app.command(name="exec")
def exec_(command: List[str] = typer.Argument(None, help="Command to run (after `--`)"),
          config: Optional[str] = ConfigOpt, robot: Optional[str] = RobotOpt,
          subdir: Optional[str] = typer.Option(None, "--dir", "-d",
                                               help="Directory under remote_root")):
    """Run a command on the robot in remote_root (or --dir)."""
    if not command:
        raise _err("nothing to run — usage: tanbaldev exec -- <cmd> [args...]")
    cfgdir = _cfgdir(config)
    cfg = _load(cfgdir)
    ep = _resolve(cfgdir, robot)
    cmd = remote.exec_remote_command(cfg.remote_root, command, subdir=subdir)
    try:
        raise typer.Exit(remote.run_interactive(ep, cmd))
    except KeyboardInterrupt:
        raise typer.Exit(130)


@app.command()
def shell(config: Optional[str] = ConfigOpt, robot: Optional[str] = RobotOpt,
          subdir: Optional[str] = typer.Option(None, "--dir", "-d",
                                               help="Directory under remote_root")):
    """Open an interactive shell on the robot in remote_root (or --dir)."""
    cfgdir = _cfgdir(config)
    cfg = _load(cfgdir)
    ep = _resolve(cfgdir, robot)
    cmd = remote.shell_remote_command(cfg.remote_root, subdir=subdir)
    try:
        raise typer.Exit(remote.run_interactive(ep, cmd))
    except KeyboardInterrupt:
        raise typer.Exit(130)


if __name__ == "__main__":  # pragma: no cover
    app()
