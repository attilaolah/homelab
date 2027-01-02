"""Shared subprocess utilities used by integration tests.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import shutil
import tempfile
from pathlib import Path

import pexpect
from pexpect.popen_spawn import PopenSpawn

ROOT = Path(__file__).resolve().parents[1]


def wait_for_child(child: PopenSpawn, *, timeout: float, wait_timeout: float) -> int:
    """Wait for output and exit, killing and reaping the child on failure.

    Returns:
        The child's exit status.
    """
    try:
        child.expect(pexpect.EOF, timeout=timeout)
        return child.proc.wait(timeout=wait_timeout)
    finally:
        if child.proc.poll() is None:
            child.proc.kill()
        child.proc.wait()


def nix_eval(*args: str) -> str:
    """Evaluate a Nix expression, keeping diagnostics separate from output.

    Returns:
        The stripped evaluation output.
    """
    nix = shutil.which("nix")
    assert nix is not None
    bash = shutil.which("bash")
    assert bash is not None
    with tempfile.TemporaryDirectory() as directory:
        output = Path(directory) / "output"
        child = PopenSpawn(
            [
                bash,
                "-c",
                'output=$1; shift; exec "$@" > "$output"',
                "nix-eval",
                str(output),
                nix,
                "eval",
                *args,
            ],
            cwd=str(ROOT),
        )
        status = wait_for_child(child, timeout=120, wait_timeout=10)
        assert child.before is not None
        assert status == 0, child.before.decode()
        return output.read_text().strip()
