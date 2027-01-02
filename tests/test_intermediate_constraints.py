"""Verify the intermediate CA's permitted certificate names.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import shutil
from pathlib import Path

import pexpect
import pytest
from pexpect.popen_spawn import PopenSpawn

EXTENSIONS = (
    Path(__file__).resolve().parents[1]
    / "modules/tags/acme/templates/intermediate_ca.ext"
)


def openssl(*args: str, check: bool = True) -> tuple[int, str]:
    """Run OpenSSL and return its exit status and output.

    Returns:
        The exit status and combined output.
    """
    executable = shutil.which("openssl")
    assert executable is not None
    child = PopenSpawn([executable, *args], encoding="utf-8", timeout=30)
    child.expect(pexpect.EOF)
    output = child.before
    assert isinstance(output, str)
    status = child.proc.wait(timeout=30)
    if check:
        assert status == 0, output
    return status, output


@pytest.fixture(scope="module")
def ca(tmp_path_factory: pytest.TempPathFactory) -> Path:
    """Create a disposable root and an intermediate with the real constraints.

    Returns:
        The directory containing the generated certificates and keys.
    """
    path = tmp_path_factory.mktemp("intermediate-constraints")
    for name in ("root", "intermediate", "leaf"):
        openssl(
            "genpkey",
            "-algorithm",
            "EC",
            "-pkeyopt",
            "ec_paramgen_curve:P-256",
            "-out",
            str(path / f"{name}.key"),
        )

    openssl(
        "req",
        "-new",
        "-x509",
        "-key",
        str(path / "root.key"),
        "-subj",
        "/CN=Test Root",
        "-addext",
        "basicConstraints=critical,CA:TRUE,pathlen:1",
        "-days",
        "1",
        "-out",
        str(path / "root.crt"),
    )
    openssl(
        "req",
        "-new",
        "-key",
        str(path / "intermediate.key"),
        "-subj",
        "/CN=Test Intermediate",
        "-out",
        str(path / "intermediate.csr"),
    )
    openssl(
        "x509",
        "-req",
        "-in",
        str(path / "intermediate.csr"),
        "-CA",
        str(path / "root.crt"),
        "-CAkey",
        str(path / "root.key"),
        "-set_serial",
        "1",
        "-days",
        "1",
        "-extfile",
        str(EXTENSIONS),
        "-out",
        str(path / "intermediate.crt"),
    )
    return path


@pytest.mark.parametrize(
    ("san", "expected_status"),
    [
        ("DNS:iris.node.dorn.haus", 0),
        ("DNS:acme.svc", 0),
        ("DNS:0.acme.svc", 0),
        ("DNS:1.acme.svc", 0),
        ("DNS:2.acme.svc", 0),
        ("DNS:iris.node.dorn.haus,DNS:postgres.svc", 0),
        ("DNS:iris.node.dorn.haus,DNS:other.dorn.haus", 2),
        ("DNS:acme.svc.dorn.haus", 2),
        ("DNS:svc", 2),
        ("DNS:other.dorn.haus", 2),
        ("DNS:node.dorn.haus", 2),
        ("DNS:svc.dorn.haus", 2),
        ("IP:192.168.1.101", 0),
        ("IP:192.168.2.1", 2),
        ("IP:2001:db8::1", 2),
    ],
)
def test_intermediate_name_constraints(
    ca: Path,
    san: str,
    expected_status: int,
) -> None:
    """Only the intended DNS subtrees and IPv4 subnet validate."""
    request = ca / "leaf.csr"
    certificate = ca / "leaf.crt"
    openssl(
        "req",
        "-new",
        "-key",
        str(ca / "leaf.key"),
        "-subj",
        "/CN=Test Leaf",
        "-addext",
        f"subjectAltName={san}",
        "-out",
        str(request),
    )
    openssl(
        "x509",
        "-req",
        "-in",
        str(request),
        "-CA",
        str(ca / "intermediate.crt"),
        "-CAkey",
        str(ca / "intermediate.key"),
        "-set_serial",
        "2",
        "-days",
        "1",
        "-copy_extensions",
        "copy",
        "-out",
        str(certificate),
    )
    status, output = openssl(
        "verify",
        "-CAfile",
        str(ca / "root.crt"),
        "-untrusted",
        str(ca / "intermediate.crt"),
        str(certificate),
        check=False,
    )
    assert status == expected_status, output
    if expected_status:
        assert (
            "permitted subtree violation" in output
            or "excluded subtree violation" in output
        )
