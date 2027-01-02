# PostgreSQL HA (Patroni + etcd)

Related: [PostgreSQL operations](postgres_operations.md), [PKI overview](../pki/overview.md), [Rollout conventions](../operations/rollout_conventions.md), [Index](../index.md).

`iris` and `acer` run a highly available **PostgreSQL** cluster managed by **Patroni** (tagged `postgres` in `inventory/data.nix`), backed by a 3-node **etcd** Raft quorum across `iris`, `acer`, and `hoya` (tagged `etcd`, with `hoya` acting as the witness/arbiter node).
This page describes the architecture; rollout, verification, client connections and switchover are in [PostgreSQL operations](postgres_operations.md).

## etcd (`acer`, `hoya`, `iris`)

- Peer traffic (`:2380`) and client traffic (`:2379`) enforce **TLS 1.3+ mTLS** using each host's short-lived SAN-only internal PKI certificate (`/run/pki/tls/tls.{crt,key}`, empty `Subject` with `critical` SAN) verified against the cold ML-DSA-65 root CA (`tls-ca`, see [PKI overview](../pki/overview.md)).
  Peer certificates are additionally pinned to `{acer,hoya,iris}.node.dorn.haus`.
- **etcd RBAC:** client access (`:2379`) additionally enforces etcd v3 API authentication (`etcdctl auth enable`).
  Administrative access uses the `root` user (`/run/secrets/vars/shared/etcd/root-password`, `0400 root:root`), while Patroni authenticates as user `patroni` with `readwrite` permission restricted to the `/service/locker/` prefix (loaded via `LoadCredential`).
  Unprivileged processes in group `tls` cannot read or write etcd keys even though they can read `/run/pki/tls/tls.key`.
- Firewall rules restrict `:2380` to `etcd` peers and `:2379` to `etcd` and `postgres` hosts.
- Tuned for eMMC / small SSD longevity (`AUTO_COMPACTION_RETENTION=1`, `HEARTBEAT_INTERVAL=200`, `ELECTION_TIMEOUT=2000`, `MAX_WALS=3`, `QUOTA_BACKEND_BYTES=536870912`).
- `etcd` watches its certificate files and reloads them automatically after each 2-day renewal.

## Patroni + PostgreSQL (`iris` primary, `acer` synchronous standby)

- `iris` has `failover_priority: 100` and `acer` has `failover_priority: 50`.
- Synchronous replication is enabled (`synchronous_mode: true`) with automatic degradation (`synchronous_mode_strict: false`) so writes have zero RPO while both nodes are healthy.
  If the standby fails unexpectedly, commits may temporarily block until Patroni's next HA loop removes the unavailable standby (up to `ttl`, 30 seconds in the worst case), after which writes resume asynchronously.
- **PostgreSQL TLS & auth:** `ssl = on`, `ssl_min_protocol_version = 'TLSv1.3'`, rejecting all plaintext TCP (`hostnossl`).
  LAN clients (`192.168.1.0/24`) must authenticate with **both** a valid client certificate signed by `tls-ca` (`clientcert=verify-ca`) and a `scram-sha-256` role password, so multiple applications sharing a host stay isolated to their own roles and databases.
- **Local root access:** `/run/postgresql` is `0750 patroni:patroni` (socket mode `0770`) with `local all all trust`, so `root` can drop into the local instance directly via `psql -U postgres` without exposing passwordless access to unprivileged local users.
- **Patroni REST API (`:8008`):** enforces both mTLS (`verify_client: required`) and HTTP Basic authentication (`patroni/restapi-password`, `0400 root:root`, loaded into `patroni.service` via `LoadCredential`), and is firewalled to `iris` and `acer` only, preventing unprivileged workloads in group `tls` from authenticating to admin endpoints.
- **Secrets:** `postgres/superuser-password`, `postgres/replication-password`, and `patroni/restapi-password` are stored as shared Clan SOPS secrets deployed only to `iris` and `acer`, while `etcd/root-password` and `etcd/patroni-password` are deployed to `acer`, `hoya`, and `iris`.
  All Patroni credentials are passed via systemd `LoadCredential`.
- **Cert rotation:** `issue-tls-certificate.service` triggers `systemctl --no-block try-reload-or-restart patroni.service` (`SIGHUP`), reloading both Patroni's REST API TLS and PostgreSQL's SSL configuration with zero dropped connections.
- **Watchdog:** `patroni-watchdog.service` loads `softdog` after hardware udev probing settles so systemd keeps exclusive ownership of the hardware watchdog (`/dev/watchdog0`, `iTCO_wdt`) while Patroni gets a dedicated software watchdog at `/dev/watchdog_patroni` (`0600 patroni:patroni`).
  Patroni runs with `watchdog.mode = "required"` (`safety_margin = 5`, 25s timeout vs 30s leader TTL) to fence a hung leader before failover.
- **Writer VIP:** the enabled `postgres-vip.service` uses VRID 32 and a local mTLS Patroni `/primary` check, starting in BACKUP and faulting until the check succeeds; Tang's keepalived instance remains separate.
  VIP polling does not provide fencing, and the required Patroni watchdog does not prove zero overlap or instant address removal during process hangs or partitions.
  The VIP has no shared TLS identity yet and is not published in DNS; see [PostgreSQL operations](postgres_operations.md) before deployment or use.

## Troubleshooting

- **Patroni cannot reach etcd with a `CommonName … will be ignored` error:** the node certificate still carries a `CN`; reissue it (see [PKI overview](../pki/overview.md)) and restart `patroni.service`.
- **`etcd.service` restart hangs on two nodes at once:** etcd waits for quorum; update etcd nodes one at a time.
