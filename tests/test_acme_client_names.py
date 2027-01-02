"""Test the identifiers and listener used by the ACME client.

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
    Path(__file__).resolve().parents[1]
    / "modules/tags/acme_client/issue_tls_certificate.sh"
)


@pytest.mark.parametrize("mode", ["issue", "renew"])
def test_dns_only_names_and_lan_listener(tmp_path: Path, mode: str) -> None:
    """Request DNS identifiers while keeping the LAN TLS-ALPN listener."""
    bash = shutil.which("bash")
    assert bash is not None
    for command, contents in {
        "lego": '#!/bin/sh\nprintf "%s\\n" "$@" > "$LOG"\n',
        "install": "#!/bin/sh\nexit 0\n",
        "mv": "#!/bin/sh\nexit 0\n",
    }.items():
        executable = tmp_path / command
        executable.write_text(contents)
        executable.chmod(0o755)

    state = tmp_path / "state"
    account = state / "accounts/acer.example_9000/test@example.com"
    account.mkdir(parents=True)
    (account / "account.json").write_text("account")
    (account / "test@example.com.key").write_text("key")
    if mode == "renew":
        certificates = state / "certificates"
        certificates.mkdir()
        (certificates / "node.example.crt").touch()
        (certificates / "node.example.key").touch()

    log = tmp_path / "calls"
    env = {
        **os.environ,
        "PATH": f"{tmp_path}:{os.environ['PATH']}",
        "LOG": str(log),
        "ACME_HOSTS": "acer",
        "ACME_DOMAIN": "example",
        "ACME_PORT": "9000",
        "ACME_ACCOUNT": "test@example.com",
        "ACME_COMMON_NAME": "node.example",
        "ACME_ADDITIONAL_DNS_NAMES": "service.example other.example",
        "ACME_LAN_IP": "192.168.1.101",
        "ACME_STATE": str(state),
        "ACME_TLS": str(tmp_path / "tls"),
        "ACME_TLS_CERTIFICATE": str(tmp_path / "tls/tls.crt"),
        "ACME_TLS_KEY": str(tmp_path / "tls/tls.key"),
        "DEPLOY_ACCOUNT": "0",
    }
    child = PopenSpawn([bash, str(SCRIPT)], env=env, encoding="utf-8", timeout=10)
    child.expect(pexpect.EOF)
    assert child.proc.wait(timeout=10) == 0, child.before
    args = log.read_text().splitlines()
    names = [args[i + 1] for i, arg in enumerate(args) if arg == "--domains"]
    assert names == ["node.example", "service.example", "other.example"]
    assert args[args.index("--tls.address") + 1] == "192.168.1.101:443"
    assert ("--force-cert-domains" in args) == (mode == "renew")
