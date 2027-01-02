"""Test certificate issuance's Pocket ID restart hook.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import os
import shutil
from pathlib import Path

import pexpect
import pytest
from pexpect.popen_spawn import PopenSpawn

SCRIPT = (
    Path(__file__).resolve().parents[1] / "modules/tags/pocket_id/restart_pocket_id.sh"
)


@pytest.mark.parametrize(
    ("state", "expected"),
    [
        ("active", "--no-block restart pocket-id.service\n"),
        ("reloading", "--no-block restart pocket-id.service\n"),
        (
            "failed",
            "reset-failed pocket-id.service\n--no-block start pocket-id.service\n",
        ),
        (
            "inactive",
            "reset-failed pocket-id.service\n--no-block start pocket-id.service\n",
        ),
        ("activating", "--no-block restart pocket-id.service\n"),
        ("deactivating", ""),
        ("unknown", ""),
        ("", ""),
    ],
)
def test_restart_after_certificate(tmp_path: Path, state: str, expected: str) -> None:
    """Restart active services and recover failed or dependency-blocked starts."""
    bash = shutil.which("bash")
    assert bash is not None
    systemctl = tmp_path / "systemctl"
    systemctl.write_text(
        '#!/bin/sh\nif [ "$1" = is-active ]; then\n  echo "$STATE"\n'
        '  [ "$STATE" = active ]\nelse\n  echo "$*" >> "$LOG"\nfi\n',
    )
    systemctl.chmod(0o755)
    log = tmp_path / "calls"
    child = PopenSpawn(
        [bash, str(SCRIPT)],
        env={**os.environ, "PATH": str(tmp_path), "STATE": state, "LOG": str(log)},
    )
    child.expect(pexpect.EOF)
    assert child.proc.wait(timeout=10) == 0
    assert (log.read_text() if log.exists() else "") == expected
