"""Test loading Homepage's systemd credentials into its process.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import os
import shutil
from pathlib import Path

import pexpect
import pytest
from pexpect.popen_spawn import PopenSpawn

SCRIPT = Path(__file__).resolve().parents[1] / "modules/tags/homepage/start_homepage.sh"


def test_load_credentials(tmp_path: Path) -> None:
    """Pass each credential to the application without changing its value."""
    bash = shutil.which("bash")
    assert bash is not None
    for name, value in [
        ("auth-secret", "session key"),
        ("client-id", "id"),
        ("client-secret", "secret"),
    ]:
        (tmp_path / name).write_text(value)
    child = PopenSpawn(
        [
            bash,
            "-e",
            str(SCRIPT),
            bash,
            "-c",
            'printf "%s|%s|%s" "$HOMEPAGE_AUTH_SECRET" "$HOMEPAGE_OIDC_CLIENT_ID" "$HOMEPAGE_OIDC_CLIENT_SECRET"',
        ],
        env={**os.environ, "CREDENTIALS_DIRECTORY": str(tmp_path)},
    )
    child.expect(pexpect.EOF)
    assert child.proc.wait(timeout=10) == 0
    assert child.before == b"session key|id|secret"


def test_missing_credential_fails(tmp_path: Path) -> None:
    """Do not start the application with missing credentials."""
    bash = shutil.which("bash")
    assert bash is not None
    child = PopenSpawn(
        [bash, "-e", str(SCRIPT), bash, "-c", "exit 0"],
        env={**os.environ, "CREDENTIALS_DIRECTORY": str(tmp_path)},
    )
    child.expect(pexpect.EOF)
    assert child.proc.wait(timeout=10) != 0


@pytest.mark.parametrize("empty", ["auth-secret", "client-id", "client-secret"])
def test_empty_credential_fails(tmp_path: Path, empty: str) -> None:
    """Reject each empty credential before starting the application."""
    bash = shutil.which("bash")
    assert bash is not None
    for name in ("auth-secret", "client-id", "client-secret"):
        (tmp_path / name).write_text("" if name == empty else "value")
    child = PopenSpawn(
        [bash, "-e", str(SCRIPT), bash, "-c", "exit 0"],
        env={**os.environ, "CREDENTIALS_DIRECTORY": str(tmp_path)},
    )
    child.expect(pexpect.EOF)
    assert child.proc.wait(timeout=10) != 0
