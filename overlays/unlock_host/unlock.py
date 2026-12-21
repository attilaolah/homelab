"""Unlock a LUKS root volume over initrd SSH.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import argparse
import re
import sys
from datetime import timedelta
from enum import IntEnum, auto

import pexpect

SSH_PORT = 2222
REMOTE_UNLOCK_COMMAND = "exec /bin/systemd-tty-ask-password-agent --watch"
CONNECT_TIMEOUT = timedelta(seconds=10)
PROMPT_TIMEOUT = timedelta(seconds=30)
SSH_DISCONNECT_EXIT_CODE = 255

KEY_PROMPT = re.compile(rb"enter passphrase for key", re.IGNORECASE)
LUKS_PROMPT = re.compile(rb"passphrase[^:\r\n]*:", re.IGNORECASE)


class _InitialEvent(IntEnum):
    """Expected outcomes before the LUKS passphrase is sent."""

    KEY_PROMPT = auto()
    LUKS_PROMPT = auto()
    EOF = auto()
    TIMEOUT = auto()


class _UnlockEvent(IntEnum):
    """Expected outcomes after the LUKS passphrase is sent."""

    REPROMPT = auto()
    EOF = auto()
    TIMEOUT = auto()


INITIAL_PATTERNS = frozendict(
    {
        _InitialEvent.KEY_PROMPT: KEY_PROMPT,
        _InitialEvent.LUKS_PROMPT: LUKS_PROMPT,
        _InitialEvent.EOF: pexpect.EOF,
        _InitialEvent.TIMEOUT: pexpect.TIMEOUT,
    },
)

UNLOCK_PATTERNS = frozendict(
    {
        _UnlockEvent.REPROMPT: LUKS_PROMPT,
        _UnlockEvent.EOF: pexpect.EOF,
        _UnlockEvent.TIMEOUT: pexpect.TIMEOUT,
    },
)


def _parse_args() -> argparse.Namespace:
    """Parse CLI arguments.

    Returns:
        Parsed target IP and known_hosts path.

    """
    parser = argparse.ArgumentParser(
        description="Unlock a LUKS root volume over initrd SSH.",
    )
    parser.add_argument("ip", help="Target host IP address.")
    parser.add_argument("known_hosts", help="Temporary known_hosts file path.")
    return parser.parse_args()


def _build_ssh_args(ip: str, known_hosts: str) -> list[str]:
    """Build OpenSSH client arguments for initrd unlock.

    Returns:
        Arguments passed to the ssh executable.

    """
    return [
        "-tt",
        "-p",
        str(SSH_PORT),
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
        f"ConnectTimeout={int(CONNECT_TIMEOUT.total_seconds())}",
        f"root@{ip}",
        REMOTE_UNLOCK_COMMAND,
    ]


def _wait_for_prompt(child: pexpect.spawn) -> int | None:
    """Wait for the LUKS passphrase prompt.

    Returns:
        Non-zero exit code on failure, or None when ready for the passphrase.

    """
    events = tuple(INITIAL_PATTERNS)
    event = events[child.expect(list(INITIAL_PATTERNS.values()))]
    if event is _InitialEvent.KEY_PROMPT:
        sys.stderr.write(
            "\nSSH private key requires a passphrase; load it into ssh-agent first.\n",
        )
        child.terminate(force=True)
        return 1
    if event is _InitialEvent.EOF:
        child.close()
        rc = child.exitstatus or 1
        sys.stderr.write(f"SSH exited before password prompt (code {rc}).\n")
        return rc
    if event is _InitialEvent.TIMEOUT:
        sys.stderr.write("\nTimed out waiting for passphrase prompt.\n")
        child.terminate(force=True)
        return 1
    return None


def _wait_for_unlock(child: pexpect.spawn) -> int | None:
    """Wait for the initrd SSH session to close after submitting the passphrase.

    Returns:
        Non-zero exit code on failure, or None when EOF is reached.

    """
    events = tuple(UNLOCK_PATTERNS)
    event = events[child.expect(list(UNLOCK_PATTERNS.values()))]
    if event is _UnlockEvent.REPROMPT:
        sys.stderr.write(
            "\nRemote host re-prompted for passphrase (wrong passphrase?).\n",
        )
        child.terminate(force=True)
        return 1
    if event is _UnlockEvent.TIMEOUT:
        sys.stderr.write("\nTimed out waiting for initrd unlock.\n")
        child.terminate(force=True)
        return 1
    return None


def main() -> int:
    """Run the LUKS unlock helper.

    Returns:
        Process exit code.

    """
    args = _parse_args()

    passphrase = sys.stdin.buffer.read().rstrip(b"\r\n")
    if not passphrase:
        sys.stderr.write("Empty LUKS passphrase on stdin.\n")
        return 1

    child = pexpect.spawn(
        "ssh",
        _build_ssh_args(args.ip, args.known_hosts),
        timeout=PROMPT_TIMEOUT.total_seconds(),
    )
    child.logfile_read = sys.stderr.buffer

    try:
        error_code = _wait_for_prompt(child)
        if error_code is not None:
            return error_code

        child.sendline(passphrase)

        error_code = _wait_for_unlock(child)
        if error_code is not None:
            return error_code
    finally:
        child.close()

    rc = child.exitstatus
    if rc == 0:
        sys.stderr.write(f"Unlocked {args.ip}; waiting for stage-2 boot.\n")
        return 0
    if rc == SSH_DISCONNECT_EXIT_CODE:
        sys.stderr.write(
            f"Initrd SSH disconnected (code {rc}) after sending passphrase to {args.ip}; verify stage-2 boot.\n",
        )
        return 0

    return rc or 1


if __name__ == "__main__":
    raise SystemExit(main())
