#!/usr/bin/env python3

import errno
import os
import pty
import select
import subprocess
import sys
import time


def main() -> int:
    if len(sys.argv) != 3:
        print("Usage: unlock.py <ip> <known_hosts>", file=sys.stderr)
        return 2

    ip = sys.argv[1]
    known_hosts = sys.argv[2]

    passphrase = sys.stdin.buffer.read().rstrip(b"\r\n")
    if not passphrase:
        print("Empty LUKS passphrase on stdin", file=sys.stderr)
        return 1

    master_fd, slave_fd = pty.openpty()
    cmd = [
        "ssh",
        "-tt",
        "-p",
        "2222",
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
        "ConnectTimeout=10",
        f"root@{ip}",
    ]

    proc = subprocess.Popen(
        cmd,
        stdin=slave_fd,
        stdout=slave_fd,
        stderr=slave_fd,
        close_fds=True,
    )
    os.close(slave_fd)

    buf = b""
    sent = False
    deadline = time.monotonic() + 30.0

    try:
        while True:
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                print("\nTimed out waiting for initrd unlock", file=sys.stderr)
                proc.terminate()
                return 1

            rlist, _, _ = select.select([master_fd], [], [], min(remaining, 0.5))
            if rlist:
                try:
                    chunk = os.read(master_fd, 4096)
                except OSError as exc:
                    if exc.errno == errno.EIO:
                        break
                    raise
                if not chunk:
                    break

                sys.stderr.buffer.write(chunk)
                sys.stderr.buffer.flush()
                buf += chunk
                lower = buf.lower()

                if b"enter passphrase for key" in lower:
                    print(
                        "\nSSH private key requires a passphrase; load it into ssh-agent first.",
                        file=sys.stderr,
                    )
                    proc.terminate()
                    return 1

                idx = lower.find(b"passphrase")
                if idx != -1 and b":" in lower[idx:]:
                    if not sent:
                        os.write(master_fd, passphrase + b"\n")
                        sent = True
                        buf = b""
                        deadline = time.monotonic() + 30.0
                    else:
                        print(
                            "\nRemote host re-prompted for passphrase (wrong passphrase?).",
                            file=sys.stderr,
                        )
                        proc.terminate()
                        return 1

            elif proc.poll() is not None:
                break
    finally:
        os.close(master_fd)
        try:
            rc = proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            rc = proc.wait()

    if sent and rc in (0, 255):
        print(f"Unlocked {ip}; waiting for stage-2 boot.", file=sys.stderr)
        return 0

    if not sent:
        print(f"SSH exited before password prompt (code {rc}).", file=sys.stderr)
    return rc or 1


if __name__ == "__main__":
    raise SystemExit(main())
