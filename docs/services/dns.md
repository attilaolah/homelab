# Service DNS

Related: [Hostnames](../operations/hostnames.md), [ACME servers](../pki/acme_servers.md), [PostgreSQL HA](postgres.md), [Tang HA](../storage/tang.md), [Index](../index.md).

## Overview

CoreDNS runs on `unio` (`0.dns.svc`, `192.168.1.117`) and `aria` (`1.dns.svc`, `192.168.1.102`), with `dns.svc` resolving to both.
Both servers serve the same inventory-derived authoritative `svc` zone and do not provide recursive DNS.
Unknown names under `svc` return NXDOMAIN and other domains are refused.
The resolvers listen on their LAN addresses and permit TCP and UDP DNS from `192.168.1.0/24` only.
Cluster hosts use a systemd-resolved DNS delegate for `~svc` with both addresses and no default route.
Other queries continue to use the existing DHCP and Tailscale DNS configuration.
Another scope advertising `~svc` can receive queries in parallel, and a more-specific route such as `~foo.svc` takes precedence for matching names.
Do not configure competing equal or more-specific `.svc` routes on DHCP or Tailscale, and check the actual routes on each client.
Bare hostnames and `*.node.dorn.haus` remain in each host's `/etc/hosts`; they are not provided by Tailscale DNS.

`0.acme.svc` identifies `acer` and `1.acme.svc` identifies `inga`; `acme.svc` resolves to both.
`0.postgres.svc` identifies `iris` and `1.postgres.svc` identifies `acer`; `postgres.svc` resolves to both, not necessarily the writable primary.
The PostgreSQL writer VIP is not published in DNS until its TLS identity and failover have been validated; see [PostgreSQL operations](postgres_operations.md).
`etcd.svc` resolves to the three etcd nodes, which also have numbered aliases.
`caddy.svc` and `tang.svc` resolve to their existing VIPs; numbered aliases identify the corresponding nodes.
The LAN prefix and VIP suffixes are defined in `inventory/data.nix`; see [Hostnames](../operations/hostnames.md) before renumbering.
`pocket-id.svc`, `homepage.svc`, and `garage.svc` identify the Pocket ID, Homepage, and Garage hosts respectively, using the inventory tag names with underscores replaced by hyphens.
The order of each service's inventory tag list determines its numbered DNS records.
Public names such as `auth.dorn.haus` and `storage.dorn.haus` remain separate from these internal service names.

These names are DNS aliases only, not new service listeners or TLS identities.
In particular, Caddy and Tang currently listen on their VIPs, not their numbered node addresses.
Existing clients should keep using the hostnames present in their certificates until explicit service SANs and listeners are configured.
Multi-address answers are not health checks or leader discovery, and applications may not retry another address when a service fails.
Systemd-resolved can switch DNS servers on transport failure, but an NXDOMAIN or a reachable server serving stale data is not a failover trigger.
If both servers are unavailable, `.svc` lookups fail rather than falling back to external DNS, provided there are no competing equal or more-specific routes.
Public DNS and Tailscale routes remain independent of these servers.

## Procedure

Build and deploy the two DNS machines before updating the other hosts.
Updating either DNS host also changes its own resolver configuration, so there is a brief window during the first update when only that server may be available; retain console or existing IP-based access.

```sh
task build -- unio aria
clan machines update unio --build-host localhost
clan machines update aria --build-host localhost
```

Verify both servers directly before rolling out the remaining machines using the usual update procedure.
Check a representative host's Tailscale domain with `resolvectl status` and `resolvectl query` before and after rollout.
Ensure both resolvers are reachable from each client subnet; the firewall currently permits only `192.168.1.0/24`.

To roll back, restore the previous repository configuration and update the clients first, then the DNS machines.
Alternatively, use the previous NixOS generation on each affected host with existing IP-based access.
Do not stop both resolvers while clients still depend on them.

## Verification

Install `dig` on the test client, then query both DNS servers directly and use the host resolver:

```sh
dig @192.168.1.117 dns.svc
dig @192.168.1.102 acme.svc
dig @192.168.1.117 missing.svc
dig @192.168.1.102 example.com
resolvectl query postgres.svc
resolvectl status
```

The combined answers should contain both addresses, the unknown `.svc` query should return NXDOMAIN, and `example.com` should return REFUSED.
Repeat the direct queries over TCP with `dig +tcp`.
For a failover check, temporarily block access to one resolver from a test client, flush its resolver cache with `resolvectl flush-caches`, and verify a fresh `.svc` query and an external query.
Restore access and repeat the block, cache flush, and queries for the other resolver.
With both blocked and no competing equal or more-specific `.svc` routes, confirm a unique unknown `.svc` lookup fails without reaching any public or Tailscale resolver, while an external query still succeeds.
Avoid blocking both in production.

## Troubleshooting

Check `systemctl status coredns` on both DNS hosts and `resolvectl status` on the client.
CoreDNS starts after network-online and retries every 10 seconds if its LAN address is not yet available; check the service journal if it continues to fail.
Numbered records are stable machine identifiers, not automatic leader or failover indicators.
Check DHCP and Tailscale DNS if `.svc` works but external queries fail.
The local zone contains IPv4 A records only; no reverse records are configured.
