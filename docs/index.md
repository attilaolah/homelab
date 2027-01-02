# Documentation index

Related: [README](../README.md).

Every page in `docs/` is listed here; add new pages to this index and review coverage manually.
The lychee prek hook checks recognized local links and anchors, but does not check external links offline or report undefined references.
Reference definitions are scoped to each Markdown file.
Each page starts with a `Related:` line linking neighbouring pages.

## Architecture

- [Cluster evolution](architecture/cluster_evolution.md): Talos/Kubernetes origins and the move to Clan, NixOS and Systemd.
- [IPv6 networking](architecture/ipv6_networking.md): dual-stack addressing, ISP pinholing and Cloudflare.

## Operations

- [Tasks](operations/tasks.md): `task build`, `update`, `update:reboot`, `cleanup`, `ping`, `unlock`.
- [Rollout conventions](operations/rollout_conventions.md): deploy order, bootstrap tags, `clan ssh` quirks.
- [Hostnames and adding a host](operations/hostnames.md): naming list and new-host checklist.

## Security

- [SOPS and operator keys](security/sops_and_keys.md): post-quantum age keys and GPG subkeys.
- [Post-LUKS secret rotation](security/secret_rotation.md): exposure and rotation history.

## Storage and disk encryption

- [LUKS overview](storage/luks_overview.md): goals, disk layout, secrets, threat model.
- [Initrd unlock](storage/luks_initrd_unlock.md): initrd networking, SSH, `task unlock`.
- [Enrolling a host into LUKS](storage/luks_enrolling_host.md): install procedure.
- [Clevis + Tang enrolment](storage/clevis_tang_enrolment.md): unattended unlock.
- [Tang HA](storage/tang.md): TPM-sealed Tang behind a VIP.

## PKI

- [PKI overview](pki/overview.md): chain, lifetimes, runtime paths.
- [Root CA](pki/root_ca.md)
- [ACME servers](pki/acme_servers.md): TPM intermediates and Step CA.
- [ACME clients](pki/acme_clients.md): Lego accounts per node.
- [Intermediate rotation](pki/intermediate_rotation.md): yearly rotation.

## Services

- [Caddy HTTPS](services/caddy.md)
- [Service DNS](services/dns.md): internal `.svc` records and resolvers.
- [Garage S3 storage](services/garage.md): single-node encrypted storage and TLS.
- [Homepage dashboard](services/homepage.md): dashboard behind Caddy.
- [Pocket ID](services/pocket_id.md): OIDC provider behind mTLS.
- [PostgreSQL HA](services/postgres.md): Patroni + etcd architecture.
- [PostgreSQL operations](services/postgres_operations.md): rollout, verification, switchover.
- [Tailscale](services/tailscale.md)
