"""Tests for rolling reboot deadlines.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import json
import os
import shutil
from pathlib import Path

import pexpect
import pytest
from pexpect.popen_spawn import PopenSpawn

ROOT = Path(__file__).resolve().parents[1]


@pytest.fixture
def update_env(tmp_path: Path) -> dict[str, str]:
    """Render the helper and provide simulated Clan and SSH commands.

    Returns:
        Environment for the helper.

    """
    inventory = tmp_path / "machines.json"
    inventory.write_text(json.dumps({"acer": "192.0.2.1"}), encoding="utf-8")
    helper = tmp_path / "update-machines"
    template = (ROOT / "overlays/update_machines/update.sh").read_text(encoding="utf-8")
    template = template.replace("@machinesJson@", str(inventory))
    template = template.replace("@orderedMachinesEscaped@", "acer")
    helper.write_text(template, encoding="utf-8")
    helper.chmod(0o755)
    for name in ("ssh", "clan"):
        target = tmp_path / name
        shutil.copy(ROOT / f"tests/fixtures/update_{name}.sh", target)
        target.chmod(0o755)
    return {
        **os.environ,
        "HELPER": str(helper),
        "PATH": f"{tmp_path}{os.pathsep}{os.environ['PATH']}",
        "REBOOT_TIMEOUT": "3",
    }


@pytest.mark.parametrize(
    ("setting", "value", "returncode", "message"),
    [
        ("FAKE_HEALTH", "running", 0, "back up and healthy (running)"),
        ("FAKE_HEALTH", "degraded", 1, "Systemd unhealthy"),
        ("FAKE_HEALTH", "stall", 1, "waiting for acer (192.0.2.1) to become healthy"),
        ("FAKE_BOOT_STALL", "1", 1, "waiting for acer (192.0.2.1) to reboot"),
    ],
)
def test_reboot_health_deadline(
    update_env: dict[str, str],
    setting: str,
    value: str,
    returncode: int,
    message: str,
) -> None:
    """Boot and health probes cannot exceed the shared reboot deadline."""
    update_env[setting] = value
    if value in {"stall", "1"}:
        update_env["REBOOT_TIMEOUT"] = "1"
    child = PopenSpawn(
        [update_env["HELPER"], "update", "--reboot"],
        env=update_env,
        encoding="utf-8",
        timeout=4,
    )
    try:
        child.sendeof()
        child.expect(pexpect.EOF)
        output = child.before
        assert isinstance(output, str)
        assert child.proc.wait(timeout=4) == returncode, output
        assert message in output
        if value == "degraded":
            assert "failed-units" in output
    finally:
        if child.proc.poll() is None:
            child.proc.kill()
            child.proc.wait(timeout=4)
