"""Tests for the LUKS unlock helper.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import io
import runpy
import sys
from dataclasses import dataclass
lazy from pathlib import Path

import pexpect
import pytest

from overlays.unlock_host import unlock

INITIAL_VALUES = list(unlock.INITIAL_PATTERNS.values())
INITIAL_KEY_PROMPT = INITIAL_VALUES.index(unlock.KEY_PROMPT)
INITIAL_LUKS_PROMPT = INITIAL_VALUES.index(unlock.LUKS_PROMPT)
INITIAL_EOF = INITIAL_VALUES.index(pexpect.EOF)
INITIAL_TIMEOUT = INITIAL_VALUES.index(pexpect.TIMEOUT)

UNLOCK_VALUES = list(unlock.UNLOCK_PATTERNS.values())
UNLOCK_REPROMPT = UNLOCK_VALUES.index(unlock.LUKS_PROMPT)
UNLOCK_EOF = UNLOCK_VALUES.index(pexpect.EOF)
UNLOCK_TIMEOUT = UNLOCK_VALUES.index(pexpect.TIMEOUT)

TARGET_IP = "192.0.2.10"
SAMPLE_INPUT = b"correct-horse-battery-staple"


@dataclass(frozen=True)
class _PromptFailureCase:
    """Parameters for a pre-passphrase prompt failure scenario."""

    event: int
    exitstatus: int | None
    expected_rc: int
    terminated: list[bool]
    expected_err: str


class _FakeChild:
    """Minimal stand-in for ``pexpect.spawn``."""

    def __init__(self, events: list[int], exitstatus: int | None = 0) -> None:
        """Store scripted expect outcomes and final exit status."""
        self._events = iter(events)
        self.exitstatus = exitstatus
        self.logfile_read: object = None
        self.sent: list[bytes] = []
        self.terminated_force: list[bool] = []
        self.closed = 0
        self.seen_patterns: list[list[object]] = []

    def expect(self, patterns: list[object]) -> int:
        """Record patterns and return the next scripted index.

        Returns:
            Index of the simulated matched pattern.

        """
        self.seen_patterns.append(patterns)
        return next(self._events)

    def sendline(self, line: bytes) -> None:
        """Record a line written to the child process."""
        self.sent.append(line)

    def terminate(self, *, force: bool = False) -> None:
        """Record a terminate request."""
        self.terminated_force.append(force)

    def close(self) -> None:
        """Record closing the child process."""
        self.closed += 1


def _configure_io(
    monkeypatch: pytest.MonkeyPatch,
    known_hosts: Path,
    stdin_data: bytes,
) -> None:
    """Patch ``sys.argv`` and ``sys.stdin`` for invoking ``unlock.main``."""
    monkeypatch.setattr(sys, "argv", ["unlock.py", TARGET_IP, str(known_hosts)])
    monkeypatch.setattr(
        sys,
        "stdin",
        io.TextIOWrapper(io.BytesIO(stdin_data), encoding="utf-8"),
    )


def _patch_spawn(
    monkeypatch: pytest.MonkeyPatch,
    child: _FakeChild,
) -> list[tuple[str, list[str], float]]:
    """Patch ``pexpect.spawn`` to return ``child`` and record invocations.

    Returns:
        Recorded ``(command, args, timeout)`` spawn tuples.

    """
    calls: list[tuple[str, list[str], float]] = []

    def fake_spawn(command: str, args: list[str], *, timeout: float) -> _FakeChild:
        calls.append((command, args, timeout))
        return child

    monkeypatch.setattr(unlock.pexpect, "spawn", fake_spawn)
    return calls


@pytest.mark.parametrize("stdin_data", [b"", b"\r\n"])
def test_empty_stdin_fails(
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
    tmp_path: Path,
    stdin_data: bytes,
) -> None:
    """Return exit code 1 without spawning SSH when stdin is empty."""
    known_hosts = tmp_path / "known_hosts"
    _configure_io(monkeypatch, known_hosts, stdin_data)
    calls = _patch_spawn(monkeypatch, _FakeChild([]))

    assert unlock.main() == 1
    assert calls == []
    assert capsys.readouterr().err == "Empty LUKS passphrase on stdin.\n"


@pytest.mark.parametrize(
    "case",
    [
        _PromptFailureCase(
            INITIAL_KEY_PROMPT,
            0,
            1,
            [True],
            "load it into ssh-agent first",
        ),
        _PromptFailureCase(
            INITIAL_EOF,
            unlock.SSH_DISCONNECT_EXIT_CODE,
            unlock.SSH_DISCONNECT_EXIT_CODE,
            [],
            "code 255",
        ),
        _PromptFailureCase(INITIAL_EOF, 0, 1, [], "code 1"),
        _PromptFailureCase(
            INITIAL_TIMEOUT,
            0,
            1,
            [True],
            "Timed out waiting for passphrase prompt",
        ),
    ],
)
def test_prompt_failures(
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
    tmp_path: Path,
    case: _PromptFailureCase,
) -> None:
    """Handle SSH key prompts, early EOF, and timeouts before sending input."""
    known_hosts = tmp_path / "known_hosts"
    _configure_io(monkeypatch, known_hosts, SAMPLE_INPUT + b"\n")
    child = _FakeChild([case.event], exitstatus=case.exitstatus)
    _patch_spawn(monkeypatch, child)

    assert unlock.main() == case.expected_rc
    assert child.sent == []
    assert child.terminated_force == case.terminated
    assert child.closed >= 1
    assert case.expected_err in capsys.readouterr().err


@pytest.mark.parametrize(
    ("event", "expected_err"),
    [
        (UNLOCK_REPROMPT, "re-prompted for passphrase"),
        (UNLOCK_TIMEOUT, "Timed out waiting for initrd unlock"),
    ],
)
def test_unlock_failures(
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
    tmp_path: Path,
    event: int,
    expected_err: str,
) -> None:
    """Terminate and fail if the host re-prompts or times out after input."""
    known_hosts = tmp_path / "known_hosts"
    _configure_io(monkeypatch, known_hosts, SAMPLE_INPUT + b"\r\n")
    child = _FakeChild([INITIAL_LUKS_PROMPT, event])
    _patch_spawn(monkeypatch, child)

    assert unlock.main() == 1
    assert child.sent == [SAMPLE_INPUT]
    assert child.terminated_force == [True]
    assert child.closed == 1
    assert expected_err in capsys.readouterr().err


@pytest.mark.parametrize(
    ("exitstatus", "expected_err"),
    [
        (0, f"Unlocked {TARGET_IP}; waiting for stage-2 boot.\n"),
        (
            unlock.SSH_DISCONNECT_EXIT_CODE,
            f"Initrd SSH disconnected (code 255) after sending passphrase to {TARGET_IP}; verify stage-2 boot.\n",
        ),
    ],
)
def test_unlock_success(
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
    tmp_path: Path,
    exitstatus: int,
    expected_err: str,
) -> None:
    """Distinguish clean SSH exit from switch-root disconnect (code 255)."""
    known_hosts = tmp_path / "known_hosts"
    _configure_io(monkeypatch, known_hosts, SAMPLE_INPUT + b"\n")
    child = _FakeChild([INITIAL_LUKS_PROMPT, UNLOCK_EOF], exitstatus=exitstatus)
    calls = _patch_spawn(monkeypatch, child)

    assert unlock.main() == 0
    assert calls == [
        (
            "ssh",
            [
                "-tt",
                "-p",
                str(unlock.SSH_PORT),
                "-o",
                "StrictHostKeyChecking=yes",
                "-o",
                f"UserKnownHostsFile={known_hosts}",
                "-o",
                "GlobalKnownHostsFile=/dev/null",
                "-o",
                "PasswordAuthentication=no",
                "-o",
                "KbdInteractiveAuthentication=no",
                "-o",
                f"ConnectTimeout={int(unlock.CONNECT_TIMEOUT.total_seconds())}",
                f"root@{TARGET_IP}",
                unlock.REMOTE_UNLOCK_COMMAND,
            ],
            unlock.PROMPT_TIMEOUT.total_seconds(),
        ),
    ]
    assert child.logfile_read is sys.stderr.buffer
    assert child.sent == [SAMPLE_INPUT]
    assert child.terminated_force == []
    assert child.closed == 1
    assert child.seen_patterns == [INITIAL_VALUES, UNLOCK_VALUES]
    assert expected_err in capsys.readouterr().err


@pytest.mark.parametrize(("exitstatus", "expected_rc"), [(2, 2), (None, 1)])
def test_unlock_unexpected_exit_status(
    monkeypatch: pytest.MonkeyPatch,
    capsys: pytest.CaptureFixture[str],
    tmp_path: Path,
    exitstatus: int | None,
    expected_rc: int,
) -> None:
    """Propagate unexpected exit codes (defaulting None to 1) after EOF."""
    known_hosts = tmp_path / "known_hosts"
    _configure_io(monkeypatch, known_hosts, SAMPLE_INPUT)
    child = _FakeChild([INITIAL_LUKS_PROMPT, UNLOCK_EOF], exitstatus=exitstatus)
    _patch_spawn(monkeypatch, child)

    assert unlock.main() == expected_rc
    assert child.closed == 1
    assert "Unlocked" not in capsys.readouterr().err


def test_prompt_regexes() -> None:
    """Match expected OpenSSH key and systemd LUKS prompts."""
    key_prompt = b"Enter passphrase for key '/home/user/.ssh/id_ed25519': "
    luks_prompt = b"Please enter passphrase for disk cryptroot (cryptroot):"

    assert unlock.KEY_PROMPT.search(key_prompt) is not None
    assert unlock.KEY_PROMPT.search(luks_prompt) is None
    assert unlock.LUKS_PROMPT.search(luks_prompt) is not None


def test_module_entrypoint(monkeypatch: pytest.MonkeyPatch, tmp_path: Path) -> None:
    """Execute the module as ``__main__`` and propagate main's exit code."""
    known_hosts = tmp_path / "known_hosts"
    _configure_io(monkeypatch, known_hosts, b"")

    with pytest.raises(SystemExit) as exc_info:
        runpy.run_path(unlock.__file__, run_name="__main__")

    assert exc_info.value.code == 1
