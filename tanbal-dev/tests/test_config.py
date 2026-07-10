import pytest

from tanbal_dev.config import ConfigError, TanbalConfig


def _valid():
    return {
        "remote_root": "~/tanbal",
        "build_command": "bash cpp/cross-compile.sh",
        "artifact": {"local": "cpp/build-docker/tanbal-cpp", "remote": "cpp/tanbal-cpp"},
        "restart_command": "systemctl restart tanbal-cpp",
    }


def test_valid_config():
    c = TanbalConfig.from_dict(_valid())
    assert c.remote_root == "~/tanbal"
    assert c.build_command.endswith("cross-compile.sh")
    assert c.artifact_local == "cpp/build-docker/tanbal-cpp"
    assert c.artifact_remote == "cpp/tanbal-cpp"


def test_missing_remote_root_raises():
    d = _valid(); del d["remote_root"]
    with pytest.raises(ConfigError, match="remote_root"):
        TanbalConfig.from_dict(d)


def test_missing_build_command_raises():
    d = _valid(); del d["build_command"]
    with pytest.raises(ConfigError, match="build_command"):
        TanbalConfig.from_dict(d)


def test_missing_artifact_raises():
    d = _valid(); del d["artifact"]
    with pytest.raises(ConfigError, match="artifact"):
        TanbalConfig.from_dict(d)


def test_restart_command_optional():
    d = _valid(); del d["restart_command"]
    assert TanbalConfig.from_dict(d).restart_command == ""
