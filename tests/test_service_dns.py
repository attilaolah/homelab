"""Exercise the generated CoreDNS configuration, not a duplicate DNS model.

SPDX-FileCopyrightText: 2026 Attila Oláh
SPDX-License-Identifier: MIT OR Apache-2.0
"""

import ipaddress
import json
import re
import shutil
import socket
import struct
import tempfile
import time
from pathlib import Path
lazy from collections.abc import Iterator

import pexpect
import pytest
from pexpect.popen_spawn import PopenSpawn

ROOT = Path(__file__).resolve().parents[1]


def _nix_eval(*args: str) -> str:
    nix = shutil.which("nix")
    assert nix is not None
    bash = shutil.which("bash")
    assert bash is not None
    # PopenSpawn merges stderr into stdout, so keep Nix diagnostics separate.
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
        child.expect(pexpect.EOF, timeout=120)
        assert child.before is not None
        assert child.proc.wait(timeout=10) == 0, child.before.decode()
        return output.read_text().strip()


@pytest.fixture(scope="module")
def records() -> dict[str, set[str]]:
    """Evaluate the inventory mapping used by the server.

    Returns:
        DNS names mapped to their addresses.

    """
    expression = "import ./modules/tags/dns/records.nix (import ./inventory/data.nix)"
    entries = json.loads(_nix_eval("--impure", "--json", "--expr", expression))
    result: dict[str, set[str]] = {}
    for entry in entries:
        for name in entry["names"]:
            result.setdefault(name, set()).add(entry["address"])
    return result


def test_inventory_records(records: dict[str, set[str]]) -> None:
    """Check the expected node and VIP addresses."""
    assert records == {
        "0.dns.svc": {"192.168.1.117"},
        "1.dns.svc": {"192.168.1.102"},
        "dns.svc": {"192.168.1.117", "192.168.1.102"},
        "0.acme.svc": {"192.168.1.122"},
        "1.acme.svc": {"192.168.1.105"},
        "acme.svc": {"192.168.1.122", "192.168.1.105"},
        "0.postgres.svc": {"192.168.1.101"},
        "1.postgres.svc": {"192.168.1.122"},
        "postgres.svc": {"192.168.1.101", "192.168.1.122"},
        "0.etcd.svc": {"192.168.1.122"},
        "1.etcd.svc": {"192.168.1.104"},
        "2.etcd.svc": {"192.168.1.101"},
        "etcd.svc": {"192.168.1.122", "192.168.1.104", "192.168.1.101"},
        "caddy.svc": {"192.168.1.43"},
        "0.caddy.svc": {"192.168.1.103"},
        "1.caddy.svc": {"192.168.1.102"},
        "tang.svc": {"192.168.1.54"},
        "0.tang.svc": {"192.168.1.104"},
        "1.tang.svc": {"192.168.1.105"},
        "2.tang.svc": {"192.168.1.101"},
        "3.tang.svc": {"192.168.1.122"},
        "auth.svc": {"192.168.1.116"},
        "homepage.svc": {"192.168.1.120"},
        "storage.svc": {"192.168.1.121"},
    }


def test_resolver_routing_and_hosts() -> None:
    """Evaluate each server's split DNS route and inventory host aliases."""
    expression = """
      let
        flake = builtins.getFlake (toString ./.);
        inventory = import ./inventory/data.nix;
        machines = [ "unio" "aria" ];
      in builtins.listToAttrs (map (machine:
        let
          config = flake.nixosConfigurations.${machine}.config;
          delegate = config.environment.etc."systemd/dns-delegate.d/svc.dns-delegate".source;
        in {
          name = machine;
          value = {
            inherit (config.networking) hosts nameservers;
            resolved = config.services.resolved.enable;
            settings = config.services.resolved.settings.Resolve;
            coredns = {
              inherit (config.systemd.services.coredns) after wants unitConfig serviceConfig;
            };
            route = builtins.readFile delegate;
            restart = builtins.elem delegate config.systemd.services.systemd-resolved.restartTriggers;
            inventoryHosts = builtins.mapAttrs (name: value: {
              inherit (value) ip;
              fqdn = "${name}.${inventory.nodeSubdomain}.${config.networking.domain}";
            }) inventory.machines;
          };
        }) machines)
    """
    machines = json.loads(_nix_eval("--impure", "--json", "--expr", expression))
    for name, config in machines.items():
        assert config["resolved"]
        assert config["route"] == (
            "[Delegate]\n"
            "DNS=192.168.1.117 192.168.1.102\n"
            "Domains=~svc\n"
            "DefaultRoute=no\n"
        )
        assert config["restart"]
        assert config["nameservers"] == []
        assert config["settings"]["DNS"] == []
        assert config["settings"]["Domains"] == []
        service = config["coredns"]
        assert "network-online.target" in service["after"]
        assert "network-online.target" in service["wants"]
        assert service["unitConfig"]["StartLimitIntervalSec"] == 0
        assert service["serviceConfig"]["Restart"] == "on-failure"
        assert service["serviceConfig"]["RestartSec"] == "10s"
        for host, inventory in config["inventoryHosts"].items():
            assert config["hosts"][inventory["ip"]] == [host, inventory["fqdn"]]
        assert config["hosts"]["127.0.0.2"] == [name]


def _query(name: str, qtype: int = 1) -> bytes:
    labels = b"".join(bytes([len(label)]) + label.encode() for label in name.split("."))
    return (
        struct.pack("!HHHHHH", 1234, 0x100, 1, 0, 0, 0)
        + labels
        + b"\0"
        + struct.pack("!HH", qtype, 1)
    )


def _response(message: bytes) -> tuple[int, set[str], set[int]]:
    pointer_mask = 0xC0
    ipv4_length = 4
    _, flags, _, count, authority_count, _ = struct.unpack_from("!HHHHHH", message)
    offset = 12
    while message[offset]:
        offset += message[offset] + 1
    offset += 5
    addresses = set()
    authority_types = set()
    for index in range(count + authority_count):
        while message[offset] and message[offset] & pointer_mask != pointer_mask:
            offset += message[offset] + 1
        offset += 2 if message[offset] & pointer_mask == pointer_mask else 1
        kind, _, _, length = struct.unpack_from("!HHIH", message, offset)
        offset += 10
        if index < count and kind == 1 and length == ipv4_length:
            addresses.add(str(ipaddress.IPv4Address(message[offset : offset + length])))
        if index >= count:
            authority_types.add(kind)
        offset += length
    return flags & 15, addresses, authority_types


@pytest.fixture(scope="module")
def dns_server(tmp_path_factory: pytest.TempPathFactory) -> Iterator[int]:
    """Run the evaluated Corefile and zone on an unprivileged local port.

    Yields:
        Local port of the server.

    """
    corefile = _nix_eval(
        "--raw",
        ".#nixosConfigurations.unio.config.services.coredns.config",
    )
    package = _nix_eval(
        "--raw",
        ".#nixosConfigurations.unio.config.services.coredns.package.outPath",
    )
    zone = re.search(r"file (/nix/store/\S+)", corefile)
    assert zone is not None
    nix_store = shutil.which("nix-store")
    assert nix_store is not None
    child = PopenSpawn([nix_store, "-r", zone.group(1), package], cwd=str(ROOT))
    child.expect(pexpect.EOF, timeout=120)
    assert child.before is not None
    assert child.proc.wait(timeout=10) == 0, child.before.decode()

    probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    probe.bind(("127.0.0.1", 0))
    port = probe.getsockname()[1]
    probe.close()
    corefile = corefile.replace(":53 {", f":{port} {{").replace(
        "bind 192.168.1.117",
        "bind 127.0.0.1",
    )
    config = tmp_path_factory.mktemp("coredns") / "Corefile"
    config.write_text(corefile)
    process = PopenSpawn([f"{package}/bin/coredns", "-conf", str(config)])
    try:
        for _ in range(100):
            if process.proc.poll() is not None:
                process.expect(pexpect.EOF)
                assert process.before is not None
                pytest.fail(f"CoreDNS exited: {process.before.decode()}")
            try:
                with socket.create_connection(("127.0.0.1", port), timeout=0.1):
                    break
            except OSError:
                time.sleep(0.05)
        else:
            pytest.fail("CoreDNS did not start")
        yield port
    finally:
        process.proc.terminate()
        process.proc.wait(timeout=5)


def _ask(
    port: int,
    name: str,
    qtype: int = 1,
    *,
    tcp: bool = False,
) -> tuple[int, set[str], set[int]]:
    packet = _query(name, qtype)
    if tcp:
        with socket.create_connection(("127.0.0.1", port), timeout=2) as client:
            client.sendall(struct.pack("!H", len(packet)) + packet)
            stream = client.makefile("rb")
            length = struct.unpack("!H", stream.read(2))[0]
            return _response(stream.read(length))
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
        client.settimeout(2)
        client.sendto(packet, ("127.0.0.1", port))
        return _response(client.recv(4096))


def test_dns_responses(dns_server: int, records: dict[str, set[str]]) -> None:
    """Exercise actual authoritative answers, negative answers and TCP."""
    nxdomain = 3
    refused = 5
    soa = 6
    for name, expected in records.items():
        assert _ask(dns_server, name)[:2] == (0, expected), name
    assert _ask(dns_server, "dns.svc", tcp=True)[:2] == (0, records["dns.svc"])
    assert _ask(dns_server, "dns.svc", qtype=28) == (0, set(), {soa})
    assert _ask(dns_server, "missing.svc") == (nxdomain, set(), {soa})
    assert _ask(dns_server, "nested.missing.svc", qtype=28) == (nxdomain, set(), {soa})
    assert _ask(dns_server, "example.com")[0] == refused
