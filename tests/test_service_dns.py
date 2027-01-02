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
import sys
import time
from pathlib import Path
lazy from collections.abc import Iterator

import pexpect
import pytest
from pexpect.popen_spawn import PopenSpawn

from tests.test_process_support import nix_eval as _nix_eval
from tests.test_process_support import wait_for_child

ROOT = Path(__file__).resolve().parents[1]


def _wait_for_nix(child: PopenSpawn, timeout: float = 120) -> None:
    status = wait_for_child(child, timeout=timeout, wait_timeout=10)
    assert child.before is not None
    assert status == 0, child.before.decode()


def test_nix_timeout_kills_and_reaps_child() -> None:
    """A timed-out subprocess must not outlive the test."""
    child = PopenSpawn([sys.executable, "-c", "import time; time.sleep(60)"])
    with pytest.raises(pexpect.TIMEOUT):
        _wait_for_nix(child, timeout=0.1)
    assert child.proc.returncode is not None


@pytest.fixture(scope="module")
def inventory() -> dict:
    """Evaluate the inventory independently of the DNS records.

    Returns:
        Inventory machines, tags and LAN settings.
    """
    expression = """
      let inventory = import ./inventory/data.nix;
      in {
        inherit (inventory) ids internal machines node tags;
        inherit (inventory.lan) prefix subnet router vips vipSuffixes;
        sampleAddress = inventory.lan.address 200;
        rootKeys = builtins.attrNames inventory;
        lanKeys = builtins.attrNames inventory.lan;
      }
    """
    return json.loads(_nix_eval("--impure", "--json", "--expr", expression))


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


def test_inventory_exported_values(inventory: dict) -> None:
    """Lock down the exported inventory, including service peer order."""
    ids = {
        "iris": 101,
        "aria": 102,
        "ilex": 103,
        "hoya": 104,
        "inga": 105,
        "aloe": 116,
        "unio": 117,
        "rosa": 120,
        "sida": 121,
        "acer": 122,
    }
    tags = {
        "acme": ["acer", "inga"],
        "acme_bootstrap": [],
        "acme_client": sorted(ids),
        "acme_client_bootstrap": [],
        "caddy": ["ilex", "aria"],
        "dns": ["unio", "aria"],
        "etcd": ["acer", "hoya", "iris"],
        "garage": ["sida"],
        "homepage": ["rosa"],
        "pocket_id": ["aloe"],
        "postgres": ["iris", "acer"],
        "tang": ["hoya", "inga", "iris", "acer"],
    }
    assert inventory == {
        "ids": ids,
        "internal": [],
        "node": {"subdomain": "node"},
        "tags": tags,
        "prefix": "192.168.1",
        "router": "192.168.1.1",
        "subnet": "192.168.1.0/24",
        "sampleAddress": "192.168.1.200",
        "rootKeys": ["ids", "internal", "lan", "machines", "node", "tags"],
        "lanKeys": ["address", "prefix", "router", "subnet", "vipSuffixes", "vips"],
        "vipSuffixes": {"caddy": 43, "postgres": 32, "tang": 54},
        "vips": {
            "caddy": "192.168.1.43",
            "postgres": "192.168.1.32",
            "tang": "192.168.1.54",
        },
        "machines": {
            name: {
                "ip": f"192.168.1.{suffix}",
                "tags": sorted(tag for tag, hosts in tags.items() if name in hosts),
            }
            for name, suffix in ids.items()
        },
    }


def test_inventory_library_internal_hosts_and_order() -> None:
    """Derive addresses and ordered tags from independent declarations."""
    expression = """
      let inventory = import ./inventory/lib.nix {
        network = { lan = "10.23.7"; vips = { service = 42; }; };
        ids = { alpha = 11; beta = 12; };
        tags = { z = [ "beta" "alpha" ]; a = [ "alpha" ]; };
        node.subdomain = "hosts";
        internal = [ "alpha" ];
      };
      in {
        inherit (inventory) ids internal machines node tags;
        inherit (inventory.lan) prefix subnet router vipSuffixes vips;
        sampleAddress = inventory.lan.address 99;
      }
    """
    assert json.loads(_nix_eval("--impure", "--json", "--expr", expression)) == {
        "ids": {"alpha": 11, "beta": 12},
        "internal": ["alpha"],
        "machines": {
            "alpha": {"ip": "10.23.0.11", "tags": ["a", "z"]},
            "beta": {"ip": "10.23.7.12", "tags": ["z"]},
        },
        "node": {"subdomain": "hosts"},
        "tags": {"a": ["alpha"], "z": ["beta", "alpha"]},
        "prefix": "10.23.7",
        "subnet": "10.23.7.0/24",
        "router": "10.23.7.1",
        "vipSuffixes": {"service": 42},
        "vips": {"service": "10.23.7.42"},
        "sampleAddress": "10.23.7.99",
    }


@pytest.mark.parametrize("prefix", ["0.0.0", "255.255.255", "1.10.100"])
def test_inventory_accepts_valid_lan_prefix(prefix: str) -> None:
    """Accept IPv4 octet boundaries while deriving the internal network."""
    expression = f"""
      let inventory = import ./inventory/lib.nix {{
        network = {{ lan = {json.dumps(prefix)}; vips = {{}}; }};
        ids = {{ alpha = 11; beta = 12; }};
        tags = {{}};
        node = {{}};
        internal = [ "alpha" ];
      }};
      in {{
        inherit (inventory.lan) prefix;
        inherit (inventory) machines;
      }}
    """
    result = json.loads(_nix_eval("--impure", "--json", "--expr", expression))
    assert result["prefix"] == prefix
    assert result["machines"]["alpha"]["ip"] == f"{prefix.rsplit('.', 1)[0]}.0.11"
    assert result["machines"]["beta"]["ip"] == f"{prefix}.12"


@pytest.mark.parametrize(
    "prefix",
    ["10.23", "10.23.7.1", "10.23.256", "256.23.7", "10.023.7", "10.x.7", ""],
)
def test_inventory_rejects_invalid_lan_prefix(prefix: str) -> None:
    """Reject malformed or noncanonical IPv4 LAN prefixes at import time."""
    expression = f"""
      builtins.tryEval (import ./inventory/lib.nix {{
        network = {{ lan = {json.dumps(prefix)}; vips = {{}}; }};
        ids = {{}};
        tags = {{}};
        node = {{}};
        internal = [];
      }})
    """
    assert not json.loads(_nix_eval("--impure", "--json", "--expr", expression))[
        "success"
    ]


def test_inventory_records(records: dict[str, set[str]], inventory: dict) -> None:
    """Check the expected node and VIP addresses."""
    ip = {host: machine["ip"] for host, machine in inventory["machines"].items()}
    vips = inventory["vips"]
    assert records == {
        "0.dns.svc": {ip["unio"]},
        "1.dns.svc": {ip["aria"]},
        "dns.svc": {ip["unio"], ip["aria"]},
        "0.acme.svc": {ip["acer"]},
        "1.acme.svc": {ip["inga"]},
        "acme.svc": {ip["acer"], ip["inga"]},
        "0.postgres.svc": {ip["iris"]},
        "1.postgres.svc": {ip["acer"]},
        "postgres.svc": {ip["iris"], ip["acer"]},
        "0.etcd.svc": {ip["acer"]},
        "1.etcd.svc": {ip["hoya"]},
        "2.etcd.svc": {ip["iris"]},
        "etcd.svc": {ip["acer"], ip["hoya"], ip["iris"]},
        "caddy.svc": {vips["caddy"]},
        "0.caddy.svc": {ip["ilex"]},
        "1.caddy.svc": {ip["aria"]},
        "tang.svc": {vips["tang"]},
        "0.tang.svc": {ip["hoya"]},
        "1.tang.svc": {ip["inga"]},
        "2.tang.svc": {ip["iris"]},
        "3.tang.svc": {ip["acer"]},
        "pocket-id.svc": {ip["aloe"]},
        "homepage.svc": {ip["rosa"]},
        "garage.svc": {ip["sida"]},
    }


def test_lan_prefix_and_vip_registry(inventory: dict) -> None:
    """A changed prefix propagates through node, router, subnet and VIP records."""
    expression = """
      let
        current = import ./inventory/data.nix;
        replacement = if current.lan.prefix == "10.20.7" then "10.21.8" else "10.20.7";
        inventory = import ./inventory/lib.nix {
          network = { lan = replacement; vips = current.lan.vipSuffixes; };
          inherit (current) ids tags node internal;
        };
      in {
        inherit replacement;
        inherit (inventory.lan) prefix router subnet vipSuffixes vips;
        inherit (inventory.machines.iris) ip;
        records = import ./modules/tags/dns/records.nix inventory;
      }
    """
    result = json.loads(_nix_eval("--impure", "--json", "--expr", expression))
    prefix = result["replacement"]
    assert result["prefix"] == prefix
    assert result["prefix"] != inventory["prefix"]
    assert result["router"] == f"{prefix}.1"
    assert result["subnet"] == f"{prefix}.0/24"
    assert result["vipSuffixes"] == inventory["vipSuffixes"]
    assert result["vips"] == {
        tag: f"{prefix}.{suffix}" for tag, suffix in inventory["vipSuffixes"].items()
    }
    assert (
        result["ip"] == f"{prefix}.{inventory['machines']['iris']['ip'].split('.')[-1]}"
    )
    entries = {
        name: entry["address"] for entry in result["records"] for name in entry["names"]
    }
    assert entries["caddy.svc"] == result["vips"]["caddy"]
    assert entries["tang.svc"] == result["vips"]["tang"]
    assert entries["postgres.svc"] != result["vips"]["postgres"]


def test_lan_runtime_configuration() -> None:
    """Check the actual firewall, listeners and VRRP values against the inventory."""
    expression = """
      let
        inventory = import ./inventory/data.nix;
        flake = builtins.getFlake (toString ./.);
        host = name: flake.nixosConfigurations.${name}.config;
      in {
        inherit (inventory.lan) subnet router vips;
        dnsRules = (host "unio").networking.firewall.extraInputRules;
        pgRules = (host "iris").networking.firewall.extraInputRules;
        garageRules = (host "sida").networking.firewall.extraInputRules;
        tangRules = (host "hoya").networking.firewall.extraInputRules;
        routerRules = (host "unio").networking.nftables.tables.homelab.content;
        tangSocket = (host "hoya").systemd.sockets.tangd.socketConfig;
        tangEnv = (host "hoya").systemd.services.keepalived.serviceConfig.Environment;
        caddyEnv = (host "ilex").systemd.services.keepalived.serviceConfig.Environment;
        caddy = (host "ilex").services.caddy.virtualHosts."http://".extraConfig;
      }
    """
    result = json.loads(_nix_eval("--impure", "--json", "--expr", expression))
    for rules in ("dnsRules", "pgRules", "garageRules", "tangRules"):
        assert f"ip saddr {result['subnet']}" in result[rules]
    assert f"ip saddr {result['router']} drop" in result["routerRules"]
    assert result["tangSocket"]["ListenStream"] == [f"{result['vips']['tang']}:7654"]
    assert result["tangSocket"]["IPAddressAllow"] == [result["subnet"]]
    for tag in ("tang", "caddy"):
        assert f'VIRTUAL_IP="{result["vips"][tag]}"' in result[f"{tag}Env"]
    assert f"bind {result['vips']['caddy']}" in result["caddy"]


def test_postgres_vip_configuration() -> None:
    """Both peers begin as backups and require a successful primary probe."""
    expression = """
      let
        inventory = import ./inventory/data.nix;
        flake = builtins.getFlake (toString ./.);
      in builtins.listToAttrs (map (name:
        let c = flake.nixosConfigurations.${name}.config;
        in { inherit name; value = {
          start = c.systemd.services.postgres-vip.serviceConfig.ExecStart;
          preStart = c.systemd.services.postgres-vip.serviceConfig.ExecStartPre;
          wantedBy = c.systemd.services.postgres-vip.wantedBy;
          rules = c.networking.firewall.extraInputRules;
          tang = c.systemd.services.keepalived.serviceConfig.ExecStart;
          config = c.environment.etc."postgres-vip/keepalived.conf".text;
        }; }) inventory.tags.postgres)
    """
    hosts = json.loads(_nix_eval("--impure", "--json", "--expr", expression))
    for host, peer, interface in (
        ("iris", "192.168.1.122", "eno1"),
        ("acer", "192.168.1.101", "enp0s20f0u3"),
    ):
        service = hosts[host]
        conf = service["config"]
        assert "state BACKUP" in conf
        assert service["wantedBy"] == ["multi-user.target"]
        assert "enable_script_security" in conf
        assert "script_user root" in conf
        assert "init_fail" in conf
        assert "weight 0" in conf
        assert "virtual_router_id 32" in conf
        assert "192.168.1.32/24" in conf
        assert f"interface {interface}" in conf
        assert peer in conf
        assert (
            f'iifname "{interface}" ip saddr {{ {peer} }} ip protocol 112 accept'
            in service["rules"]
        )
        assert "/run/postgres-vip/keepalived.pid" in service["start"]
        assert (
            "--config-test --use-file /etc/postgres-vip/keepalived.conf"
            in service["preStart"]
        )
        assert "/run/keepalived/keepalived.conf" in service["tang"]


def test_dns_firewall_rules() -> None:
    """DNS servers accept UDP and TCP port 53 only from the LAN to their LAN IP."""
    expression = """
      let
        inventory = import ./inventory/data.nix;
        flake = builtins.getFlake (toString ./.);
      in {
        inherit (inventory.lan) subnet;
        servers = builtins.listToAttrs (map (machine:
          let config = flake.nixosConfigurations.${machine}.config;
          in {
            name = machine;
            value = {
              listen = config.homelab.lan.ip4;
              rules = config.networking.firewall.extraInputRules;
            };
          }) inventory.tags.dns);
      }
    """
    evaluated = json.loads(_nix_eval("--impure", "--json", "--expr", expression))
    for server in evaluated["servers"].values():
        rules = [line for line in server["rules"].splitlines() if "dport 53" in line]
        assert rules == [
            f"ip saddr {evaluated['subnet']} ip daddr {server['listen']} {protocol} dport 53 accept"
            for protocol in ("udp", "tcp")
        ]


def test_records_follow_inventory_tag_order() -> None:
    """Reordering inventory tags changes numbered records without another list."""
    expression = """
      let
        inventory = import ./inventory/data.nix;
        reverse = list: builtins.genList
          (index: builtins.elemAt list (builtins.length list - index - 1))
          (builtins.length list);
        tags = inventory.tags // builtins.listToAttrs (map (name: {
          inherit name;
          value = reverse inventory.tags.${name};
        }) [ "dns" "acme" "etcd" "postgres" "caddy" "tang" ]);
      in {
        inherit tags;
        inherit (inventory) machines;
        records = import ./modules/tags/dns/records.nix (inventory // { inherit tags; });
      }
    """
    evaluated = json.loads(_nix_eval("--impure", "--json", "--expr", expression))
    names = {
        name: entry["address"]
        for entry in evaluated["records"]
        for name in entry["names"]
        if name[0].isdigit()
    }
    for tag in ("dns", "acme", "etcd", "postgres", "caddy", "tang"):
        for index, host in enumerate(evaluated["tags"][tag]):
            assert names[f"{index}.{tag}.svc"] == evaluated["machines"][host]["ip"]


def test_records_follow_category_order(inventory: dict) -> None:
    """Record groups follow their category lists without an extra order list."""
    expression = "import ./modules/tags/dns/records.nix (import ./inventory/data.nix)"
    entries = json.loads(_nix_eval("--impure", "--json", "--expr", expression))
    numbered = ("acme", "dns", "etcd", "postgres")
    ha = ("caddy", "tang")
    singletons = ("garage", "homepage", "pocket_id")
    expected_names = [
        [f"{index}.{tag}.svc", f"{tag}.svc"]
        for tag in numbered
        for index in range(len(inventory["tags"][tag]))
    ]
    expected_names += [
        [f"{index}.{tag}.svc"]
        for tag in ha
        for index in range(len(inventory["tags"][tag]))
    ]
    expected_names += [[f"{tag}.svc"] for tag in ha]
    expected_names += [[f"{tag.replace('_', '-')}.svc"] for tag in singletons]
    assert [entry["names"] for entry in entries] == expected_names


@pytest.mark.parametrize("tag", ["garage", "homepage", "pocket_id"])
def test_singleton_records_reject_empty_tags(tag: str) -> None:
    """Singleton DNS services require a tagged host with a useful error."""
    expression = f"""
      let
        inventory = import ./inventory/data.nix;
        tags = inventory.tags // {{ {tag} = []; }};
      in import ./modules/tags/dns/records.nix (inventory // {{ inherit tags; }})
    """
    with pytest.raises(
        AssertionError,
        match=f"DNS singleton service '{tag}' requires at least one tagged host",
    ):
        _nix_eval("--impure", "--json", "--expr", expression)


def test_vrrp_follows_inventory_tag_order() -> None:
    """Keep DNS numbering and VRRP preference aligned when peers are reordered."""
    expression = """
      let
        inventory = import ./inventory/data.nix;
        vrrp = import ./modules/lib/vrrp.nix;
        reverse = list: builtins.genList
          (index: builtins.elemAt list (builtins.length list - index - 1))
          (builtins.length list);
        flake = builtins.getFlake (toString ./.);
        service = tag: priorities: {
          hosts = inventory.tags.${tag};
          original = vrrp inventory.tags.${tag} priorities;
          reversed = vrrp (reverse inventory.tags.${tag}) priorities;
          environments = builtins.listToAttrs (map (host: {
            name = host;
            value = flake.nixosConfigurations.${host}.config.systemd.services.keepalived.serviceConfig.Environment;
          }) inventory.tags.${tag});
        };
      in {
        caddy = service "caddy" [ 150 100 ];
        tang = service "tang" [ 150 140 120 100 ];
      }
    """
    services = json.loads(_nix_eval("--impure", "--json", "--expr", expression))
    for tag, priorities in (("caddy", [150, 100]), ("tang", [150, 140, 120, 100])):
        service = services[tag]
        for key, hosts in (
            ("original", service["hosts"]),
            ("reversed", service["hosts"][::-1]),
        ):
            host_priorities = zip(hosts, priorities, strict=True)
            for index, (host, priority) in enumerate(host_priorities):
                state = "MASTER" if index == 0 else "BACKUP"
                assert service[key][host] == {"priority": priority, "state": state}
                if key == "original":
                    assert (
                        f'VRRP_PRIORITY="{priority}"' in service["environments"][host]
                    )
                    assert f'VRRP_STATE="{state}"' in service["environments"][host]


def test_resolver_routing_and_hosts(inventory: dict) -> None:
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
            inherit (inventory) node;
            resolved = config.services.resolved.enable;
            settings = config.services.resolved.settings.Resolve;
            coredns = {
              inherit (config.systemd.services.coredns) after wants unitConfig serviceConfig;
            };
            route = builtins.readFile delegate;
            restart = builtins.elem delegate config.systemd.services.systemd-resolved.restartTriggers;
            inventoryHosts = builtins.mapAttrs (name: value: {
              inherit (value) ip;
              fqdn = "${name}.${inventory.node.subdomain}.${config.networking.domain}";
            }) inventory.machines;
          };
        }) machines)
    """
    machines = json.loads(_nix_eval("--impure", "--json", "--expr", expression))
    for name, config in machines.items():
        assert config["node"] == {"subdomain": "node"}
        assert config["resolved"]
        assert config["route"] == (
            "[Delegate]\n"
            f"DNS={' '.join(inventory['machines'][host]['ip'] for host in inventory['tags']['dns'])}\n"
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
        for host, host_inventory in config["inventoryHosts"].items():
            assert host_inventory["fqdn"] == f"{host}.node.dorn.haus"
            assert config["hosts"][host_inventory["ip"]] == [
                host,
                host_inventory["fqdn"],
            ]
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
    expression = """
      let
        flake = builtins.getFlake (toString ./.);
        coredns = flake.nixosConfigurations.unio.config.services.coredns;
        package = flake.inputs.nixpkgs.legacyPackages.${builtins.currentSystem}.coredns;
      in {
        corefile = coredns.config;
        listen = flake.nixosConfigurations.unio.config.homelab.lan.ip4;
        zone = import ./modules/tags/dns/zone.nix {
          lib = flake.inputs.nixpkgs.lib;
          inventory = import ./inventory/data.nix;
        };
        package = package.outPath;
        packageDerivation = package.drvPath;
      }
    """
    evaluated = json.loads(_nix_eval("--impure", "--json", "--expr", expression))
    corefile = evaluated["corefile"]
    package = evaluated["package"]
    zone = re.search(r"file (/nix/store/\S+)", corefile)
    assert zone is not None
    nix_store = shutil.which("nix-store")
    assert nix_store is not None
    # Realize only the native executable; the generated zone is written locally.
    child = PopenSpawn(
        [nix_store, "-r", evaluated["packageDerivation"]],
        cwd=str(ROOT),
    )
    _wait_for_nix(child)
    directory = tmp_path_factory.mktemp("coredns")
    zone_path = directory / "service-dns.zone"
    zone_path.write_text(evaluated["zone"])
    corefile = corefile.replace(zone.group(1), str(zone_path))

    probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    probe.bind(("127.0.0.1", 0))
    port = probe.getsockname()[1]
    probe.close()
    assert corefile.count(":53 {") == 1
    assert corefile.count(f"bind {evaluated['listen']}") == 1
    corefile = corefile.replace(":53 {", f":{port} {{").replace(
        f"bind {evaluated['listen']}",
        "bind 127.0.0.1",
    )
    config = directory / "Corefile"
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
    assert _ask(dns_server, "auth.svc") == (nxdomain, set(), {soa})
    assert _ask(dns_server, "storage.svc") == (nxdomain, set(), {soa})
    assert _ask(dns_server, "nested.missing.svc", qtype=28) == (nxdomain, set(), {soa})
    assert _ask(dns_server, "example.com")[0] == refused
