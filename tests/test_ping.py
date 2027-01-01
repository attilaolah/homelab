"""Tests for the task ping wrapper and its machine selection.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import json
import os
import shutil
import subprocess  # ruff: ignore[suspicious-subprocess-import]
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
MACHINES = {"acer": "192.0.2.1", "hoya": "192.0.2.2", "sida": "192.0.2.3"}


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


def _run(ping_env: dict[str, str], *args: str) -> subprocess.CompletedProcess[str]:
    task = shutil.which("task", path=ping_env["PATH"])
    assert task is not None
    return subprocess.run(  # ruff: ignore[subprocess-without-shell-equals-true]
        [task, "--silent", "ping", *args],
        cwd=ROOT,
        env=ping_env,
        capture_output=True,
        text=True,
        check=False,
    )


def _probes(ping_env: dict[str, str]) -> list[str]:
    return Path(ping_env["FAKE_PING_LOG"]).read_text(encoding="utf-8").splitlines()


def test_direnv_watches_update_machines_sources() -> None:
    """Changes to the packaged helper cause direnv to reload it."""
    envrc = (ROOT / ".envrc").read_text(encoding="utf-8")
    assert "watch_file overlays/update_machines/default.nix" in envrc
    assert "watch_file overlays/update_machines/update.sh" in envrc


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
    assert "acer (192.0.2.1) is reachable" in result.stdout


def test_ping_rejects_unknown_hosts_before_probing(ping_env: dict[str, str]) -> None:
    """Invalid selections fail before any ping is executed."""
    result = _run(ping_env, "--", "acer", "unknown")
    assert result.returncode != 0
    assert "Unknown machine: unknown" in result.stderr
    assert _probes(ping_env) == []
