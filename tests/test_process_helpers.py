"""Verify subprocess timeout cleanup for the integration tests.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import sys

import pexpect
import pytest
from pexpect.popen_spawn import PopenSpawn

from tests.test_process_support import wait_for_child


@pytest.mark.parametrize("encoding", [None, "utf-8"])
def test_expect_timeout_reaps_child(encoding: str | None) -> None:
    """Both byte and text output subprocesses are reaped on an EOF timeout."""
    child = PopenSpawn(
        [sys.executable, "-c", "import time; time.sleep(60)"],
        encoding=encoding,
    )
    with pytest.raises(pexpect.TIMEOUT):
        wait_for_child(child, timeout=0.1, wait_timeout=0.1)
    assert child.proc.returncode is not None


def test_exit_timeout_reaps_child() -> None:
    """Reap a process that closes its output but does not exit."""
    child = PopenSpawn(
        [
            sys.executable,
            "-c",
            "import os, time; os.close(1); os.close(2); time.sleep(60)",
        ],
    )
    # The project's lint policy forbids importing subprocess even for its exception.
    with pytest.raises(Exception, match="timed out") as error:
        wait_for_child(child, timeout=10, wait_timeout=0.1)
    assert type(error.value).__module__ == "subprocess"
    assert type(error.value).__name__ == "TimeoutExpired"
    assert child.proc.returncode is not None


def test_completed_child_status_and_output() -> None:
    """Preserve output and status even for unsuccessful commands."""
    child = PopenSpawn([
        sys.executable,
        "-c",
        "print('diagnostic'); raise SystemExit(2)",
    ])
    status = 2
    assert wait_for_child(child, timeout=10, wait_timeout=10) == status
    assert child.before == b"diagnostic\n"
