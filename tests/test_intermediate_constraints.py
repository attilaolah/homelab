"""Verify the intermediate CA's permitted certificate names.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import ipaddress
import shutil
from pathlib import Path

import pexpect
import pytest
from pexpect.popen_spawn import PopenSpawn

from tests.test_service_dns import _nix_eval

ROOT = Path(__file__).resolve().parents[1]


@pytest.fixture(scope="module")
def lan_subnet() -> ipaddress.IPv4Network:
    """Read the LAN subnet from inventory for certificate constraints and SANs.

    Returns:
        The inventory LAN subnet.
    """
    subnet = _nix_eval(
        "--impure",
        "--raw",
        "--expr",
        "(import ./inventory/data.nix).lan.subnet",
    )
    return ipaddress.IPv4Network(subnet)


@pytest.fixture(scope="module")
def extensions(
    tmp_path_factory: pytest.TempPathFactory,
    lan_subnet: ipaddress.IPv4Network,
) -> Path:
    """Render the same template as the explicit TPM signing command.

    Returns:
        The rendered OpenSSL extensions file.
    """
    nix = shutil.which("nix")
    assert nix is not None
    expression = """
      let
        inventory = import ./inventory/data.nix;
        template = import ./modules/lib/template.nix;
      in template ./modules/tags/acme/templates/intermediate_ca.ext {
        lanNetwork = inventory.lan.address 0;
      }
    """
    output = tmp_path_factory.mktemp("intermediate-extensions") / "intermediate_ca.ext"
    bash = shutil.which("bash")
    assert bash is not None
    child = PopenSpawn(
        [
            bash,
            "-c",
            'output=$1; shift; exec "$@" > "$output"',
            "nix-eval",
            str(output),
            nix,
            "eval",
            "--impure",
            "--raw",
            "--expr",
            expression,
        ],
        cwd=str(ROOT),
    )
    child.expect(pexpect.EOF, timeout=120)
    assert child.before is not None
    assert child.proc.wait(timeout=10) == 0, child.before.decode()
    assert output.read_text() == (
        "basicConstraints = critical, CA:true, pathlen:0\n"
        "keyUsage = critical, keyCertSign, cRLSign\n"
        "extendedKeyUsage = serverAuth, clientAuth\n"
        "subjectKeyIdentifier = hash\n"
        "authorityKeyIdentifier = keyid:always,issuer\n"
        "nameConstraints = critical, permitted;DNS:.node.dorn.haus, "
        f"permitted;DNS:.svc, permitted;IP:{lan_subnet.network_address}/{lan_subnet.netmask}, "
        "excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0\n"
    )
    return output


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
def ca(tmp_path_factory: pytest.TempPathFactory, extensions: Path) -> Path:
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
        str(extensions),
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
        ("IP:inside-lan", 0),
        ("IP:outside-lan", 2),
        ("IP:2001:db8::1", 2),
    ],
)
def test_intermediate_name_constraints(
    ca: Path,
    san: str,
    expected_status: int,
    lan_subnet: ipaddress.IPv4Network,
) -> None:
    """Only the intended DNS subtrees and IPv4 subnet validate."""
    if san == "IP:inside-lan":
        san = f"IP:{lan_subnet.network_address + 1}"
    elif san == "IP:outside-lan":
        outside = ipaddress.IPv4Address(
            int(lan_subnet.network_address) ^ lan_subnet.num_addresses,
        )
        san = f"IP:{outside}"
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
