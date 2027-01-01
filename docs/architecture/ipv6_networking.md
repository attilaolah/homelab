# IPv6 networking

Related: [Cluster evolution](cluster_evolution.md), [Caddy HTTPS](../services/caddy.md), [Tailscale](../services/tailscale.md), [Index](../index.md).

## Physical topology

The cluster machines are connected to an ISP-provided router via inexpensive 1 Gbps, L2-only switches.
The router only advertises a global unicast prefix, with no ULA (unique local address).
The prefix belongs to the `2000::/3` range.

## Addressing

Most nodes are configured to run in dual-stack mode:

- IPv4: `192.168.1.0/24`, with each host's last octet derived from its machine ID (see [Hostnames and adding a host](../operations/hostnames.md)).
- IPv6: the advertised IPv6 GUA subnet.
- Link-local: the automatic `fe80::/10` subnet.

## Ingress

The router has IPv6 pinholing configured to access the load balancers from the outside.
Cloudflare sits in front of the load balancers and provides IPv4 connectivity.
Public certificate issuance for [Caddy HTTPS](../services/caddy.md) uses Cloudflare DNS-01, so no public port forwarding is needed for issuance.
