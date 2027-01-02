"""Test the Pocket ID PostgreSQL password file helper.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import os
import shutil
from pathlib import Path

import pexpect
import pytest
from pexpect.popen_spawn import PopenSpawn

SCRIPT = Path(__file__).resolve().parents[1] / "modules/tags/pocket_id/write_pgpass.sh"
PRIVATE_MODE = 0o600


def _run(credentials: Path, output: Path) -> int:
    bash = shutil.which("bash")
    assert bash is not None
    child = PopenSpawn(
        [bash, str(SCRIPT), str(output)],
        env={**os.environ, "CREDENTIALS_DIRECTORY": str(credentials)},
    )
    child.expect(pexpect.EOF)
    return child.proc.wait(timeout=10)


def test_pgpass_is_private_and_current(tmp_path: Path) -> None:
    """Write a private passfile and refresh it when the credential changes."""
    password = "ab" * 32
    (tmp_path / "postgres-password").write_text(password)
    output = tmp_path / "pgpass"
    assert _run(tmp_path, output) == 0
    assert output.read_text() == f"*:5432:pocket_id:pocket_id:{password}\n"
    assert output.stat().st_mode & 0o777 == PRIVATE_MODE
    (tmp_path / "postgres-password").write_text("cd" * 32)
    assert _run(tmp_path, output) == 0
    assert output.read_text().endswith("cd" * 32 + "\n")


@pytest.mark.parametrize(
    "password",
    ["invalid", "", "ab" * 31, "ab" * 32 + "a", "ab" * 32 + ":", "AB" * 32],
)
def test_invalid_password_fails(tmp_path: Path, password: str) -> None:
    """Reject missing and malformed secrets without producing a passfile."""
    (tmp_path / "postgres-password").write_text(password)
    output = tmp_path / "pgpass"
    assert _run(tmp_path, output) != 0
    assert not output.exists()
