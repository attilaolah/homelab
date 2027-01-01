# PostgreSQL HA (Patroni + etcd)

`iris` and `acer` run a highly available **PostgreSQL 19** cluster managed by
**Patroni** (tagged `postgres` in `inventory/data.nix`), backed by a 3-node
**etcd** Raft quorum across `iris`, `acer`, and `hoya` (tagged `etcd`, with
`hoya` acting as the witness/arbiter node).

## Architecture

- **etcd (`acer`, `hoya`, `iris`):**
  - Peer traffic (`:2380`) and client traffic (`:2379`) enforce **TLS 1.3+
    mTLS** using each host's short-lived internal PKI certificate
    (`/run/pki/tls/tls.{crt,key}`) verified against the cold ML-DSA-65 root CA
    (`tls-ca`). Peer certificates are additionally pinned to
    `{acer,hoya,iris}.node.dorn.haus`.
  - Firewall rules restrict `:2380` to `etcd` peers and `:2379` to `etcd` and
    `postgres` hosts.
  - Tuned for eMMC / small SSD longevity (`AUTO_COMPACTION_RETENTION=1`,
    `HEARTBEAT_INTERVAL=200`, `ELECTION_TIMEOUT=2000`, `MAX_WALS=3`,
    `QUOTA_BACKEND_BYTES=536870912`).
  - `etcd` watches its certificate files and reloads them automatically after
    each 2-day renewal.
- **Patroni + PostgreSQL 19 (`iris` primary, `acer` synchronous standby):**
  - `iris` has `failover_priority: 100` and `acer` has `failover_priority: 50`.
  - Synchronous replication is enabled (`synchronous_mode: true`) with automatic
    degradation (`synchronous_mode_strict: false`) so writes have zero RPO while
    both nodes are healthy and never stall if the standby is offline.
  - **PostgreSQL TLS & auth:** `ssl = on`, `ssl_min_protocol_version = 'TLSv1.3'`,
    rejecting all plaintext TCP (`hostnossl`). LAN clients (`192.168.1.0/24`)
    must authenticate with **both** a valid client certificate signed by
    `tls-ca` (`clientcert=verify-ca`) and a `scram-sha-256` role password, so
    multiple applications sharing a host stay isolated to their own roles and
    databases.
  - **Local root access:** `/run/postgresql` is `0750 patroni:patroni` (socket
    mode `0770`) with `local all all trust`, so `root` can drop into the local
    instance directly via `psql -U postgres` without exposing passwordless
    access to unprivileged local users.
  - **Patroni REST API (`:8008`):** enforces mTLS (`verify_client: required`)
    and is firewalled to `iris` and `acer` only.
  - **Secrets:** `postgres/superuser-password` and `postgres/replication-password`
    are stored as shared Clan SOPS secrets deployed only to `iris` and `acer`
    and passed to Patroni via systemd `LoadCredential`.
  - **Cert rotation:** `issue-tls-certificate.service` triggers
    `systemctl --no-block try-reload-or-restart patroni.service` (`SIGHUP`),
    reloading both Patroni's REST API TLS and PostgreSQL's SSL configuration
    with zero dropped connections.
  - **Watchdog:** Patroni's watchdog is disabled (`mode: off`) because systemd
    already owns the hardware watchdog on `iris` and `acer`.

## Initial rollout

1. Generate the shared PostgreSQL superuser and replication passwords
   (encrypted to `iris`, `acer`, and the operator admin key via Clan SOPS):

   ```sh
   clan vars generate iris acer --generator postgres
   ```

2. Commit the generated encrypted variables under `vars/shared/postgres/`.
3. Deploy `hoya` and `iris` first, wait until `iris` initializes as the `locker`
   primary (`clan ssh iris -c bash -lc 'patronictl list'`), then deploy `acer`
   to complete the 3-node etcd quorum and join as synchronous standby:

   ```sh
   clan machines update hoya iris --build-host localhost
   clan ssh iris -c bash -lc 'patronictl list'
   clan machines update acer --build-host localhost
   ```

## Verification

Check etcd quorum health (from `iris`, `acer`, or `hoya`):

```sh
clan ssh iris -c bash -lc 'etcdctl endpoint health --cluster'
```

Check Patroni cluster state (expected: `iris` as `Leader`, `acer` as
`Sync Standby` with `streaming` state):

```sh
clan ssh iris -c bash -lc 'patronictl list'
```

Drop into PostgreSQL as `root` over the local Unix socket:

```sh
clan ssh iris -c psql -U postgres -c 'SELECT version(), pg_is_in_recovery();'
```

## Connecting from applications

No VIP is used. Clients connect directly with libpq / pgx multi-host connection
strings so `sslmode=verify-full` validates each host's real node certificate and
automatically routes writes to whichever node is currently primary:

```text
postgresql://<role>:<password>@iris.node.dorn.haus:5432,acer.node.dorn.haus:5432/<db>?target_session_attrs=read-write&sslmode=verify-full&sslrootcert=/etc/ssl/certs/ca-bundle.crt&sslcert=/run/pki/tls/tls.crt&sslkey=/run/pki/tls/tls.key
```

Applications connecting over mTLS need read access to `/run/pki/tls/tls.key`
(add the service to `SupplementaryGroups = ["tls"]`).

## Planned switchover

To move the primary back to `iris` after a failover or before maintenance on
`iris`:

```sh
clan ssh iris -c bash -lc 'patronictl switchover --candidate iris --force'
```
