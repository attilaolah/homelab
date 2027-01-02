"""Tests for the task ping wrapper and its machine selection.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import json
import os
import shutil
import tempfile
from pathlib import Path
from typing import NamedTuple

import pexpect
import pytest
from pexpect.popen_spawn import PopenSpawn

ROOT = Path(__file__).resolve().parents[1]
MACHINES = {"acer": "192.0.2.1", "hoya": "192.0.2.2", "sida": "192.0.2.3"}


class Result(NamedTuple):
    """The exit status and separate output streams of a command."""

    returncode: int
    stdout: str
    stderr: str


@pytest.fixture
def ping_env(tmp_path: Path) -> dict[str, str]:
    """Render the helper with a small inventory and install a fake ping.

    Returns:
        Environment for executing the task with the rendered helper.

    """
    inventory = tmp_path / "machines.json"
    inventory.write_text(json.dumps(MACHINES))
    helper = tmp_path / "update_machines"
    template = (ROOT / "overlays/update_machines/update.sh").read_text()
    template = template.replace("@machinesJson@", str(inventory))
    helper.write_text(template.replace("@orderedMachinesEscaped@", "acer hoya sida"))
    helper.chmod(0o755)
    fake_ping = tmp_path / "ping"
    shutil.copy(ROOT / "tests/fixtures/ping.sh", fake_ping)
    fake_ping.chmod(0o755)
    log = tmp_path / "ping.log"
    log.touch()
    return {
        **os.environ,
        "UPDATE_MACHINES": str(helper),
        "PATH": f"{tmp_path}{os.pathsep}{os.environ['PATH']}",
        "FAKE_PING_LOG": str(log),
    }


def _run(ping_env: dict[str, str], *args: str) -> Result:
    task = shutil.which("task", path=ping_env["PATH"])
    assert task is not None
    with tempfile.TemporaryFile(mode="w+", encoding="utf-8") as stderr_file:

        def redirect_stderr() -> None:
            os.dup2(stderr_file.fileno(), 2)

        child = PopenSpawn(
            [task, "--silent", "ping", *args],
            cwd=str(ROOT),
            env=ping_env,
            encoding="utf-8",
            timeout=60,
            preexec_fn=redirect_stderr,
        )
        try:
            child.sendeof()
            child.expect(pexpect.EOF)
            stdout = child.before
            assert isinstance(stdout, str)
            returncode = child.proc.wait(timeout=60)
        finally:
            if child.proc.poll() is None:
                child.proc.kill()
                child.proc.wait(timeout=60)
        stderr_file.seek(0)
        stderr = stderr_file.read()
    return Result(returncode, stdout, stderr)


def _probes(ping_env: dict[str, str]) -> list[str]:
    return Path(ping_env["FAKE_PING_LOG"]).read_text(encoding="utf-8").splitlines()


def test_direnv_watches_machine_data_not_helper_sources() -> None:
    """Helper source changes require an explicit direnv reload."""
    envrc = (ROOT / ".envrc").read_text(encoding="utf-8")
    assert "watch_file inventory/data.nix" in envrc
    assert "watch_file inventory/lib.nix" in envrc
    assert "watch_file overlays/update_machines/default.nix" not in envrc
    assert "watch_file overlays/update_machines/update.sh" not in envrc


def test_ping_all_hosts_in_default_order(ping_env: dict[str, str]) -> None:
    """Each inventory IP is checked once in the supplied default order."""
    result = _run(ping_env)
    assert result.returncode == 0, result.stderr
    assert _probes(ping_env) == [f"-c 1 {ip}" for ip in MACHINES.values()]
    for machine, ip in MACHINES.items():
        assert f"{machine} ({ip}) is reachable" in result.stdout


def test_ping_selected_hosts_continues_after_failure(ping_env: dict[str, str]) -> None:
    """A failed first probe does not prevent later selected hosts being checked."""
    ping_env["FAKE_PING_FAIL_IP"] = MACHINES["sida"]
    result = _run(ping_env, "--", "sida", "acer", "sida")
    assert result.returncode != 0
    assert _probes(ping_env) == [f"-c 1 {MACHINES['sida']}", f"-c 1 {MACHINES['acer']}"]
    assert "sida (192.0.2.3) is unreachable" in result.stderr
    assert "sida (192.0.2.3) is unreachable" not in result.stdout
    assert "acer (192.0.2.1) is reachable" in result.stdout
    assert "acer (192.0.2.1) is reachable" not in result.stderr


def test_ping_rejects_unknown_hosts_before_probing(ping_env: dict[str, str]) -> None:
    """Invalid selections fail before any ping is executed."""
    result = _run(ping_env, "--", "acer", "unknown")
    assert result.returncode != 0
    assert "Unknown machine: unknown" in result.stderr
    assert _probes(ping_env) == []
