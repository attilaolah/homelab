# PostgreSQL HA (Patroni + etcd)

`iris` and `acer` run a highly available **PostgreSQL 19** cluster managed by
**Patroni** (tagged `postgres` in `inventory/data.nix`), backed by a 3-node
**etcd** Raft quorum across `iris`, `acer`, and `hoya` (tagged `etcd`, with
`hoya` acting as the witness/arbiter node).

## Architecture

- **etcd (`acer`, `hoya`, `iris`):**
  - Peer traffic (`:2380`) and client traffic (`:2379`) enforce **TLS 1.3+
    mTLS** using each host's short-lived SAN-only internal PKI certificate
    (`/run/pki/tls/tls.{crt,key}`, empty `Subject` with `critical` SAN)
    verified against the cold ML-DSA-65 root CA (`tls-ca`). Peer certificates
    are additionally pinned to `{acer,hoya,iris}.node.dorn.haus`.
  - **etcd RBAC:** client access (`:2379`) additionally enforces etcd v3
    authentication (`etcdctl auth enable`). Administrative access uses the
    `root` user (`/run/secrets/vars/shared/etcd/root-password`, `0400 root:root`),
    while Patroni authenticates as user `patroni` with `readwrite` permission
    restricted to the `/service/locker/` prefix (loaded via `LoadCredential`).
    Unprivileged processes in group `tls` cannot read or write etcd keys even
    though they can read `/run/pki/tls/tls.key`.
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
    both nodes are healthy. If the standby fails unexpectedly, commits may
    temporarily block until Patroni's next HA loop removes the unavailable
    standby (up to `ttl`, 30 seconds in the worst case), after which writes
    resume asynchronously.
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
  - **Patroni REST API (`:8008`):** enforces both mTLS (`verify_client:
required`) and HTTP Basic authentication (`patroni/restapi-password`,
    `0400 root:root`, loaded into `patroni.service` via `LoadCredential`), and
    is firewalled to `iris` and `acer` only, preventing unprivileged workloads
    in group `tls` from authenticating to admin endpoints.
  - **Secrets:** `postgres/superuser-password`, `postgres/replication-password`,
    and `patroni/restapi-password` are stored as shared Clan SOPS secrets
    deployed only to `iris` and `acer`, while `etcd/root-password` and
    `etcd/patroni-password` are deployed to `acer`, `hoya`, and `iris`. All
    Patroni credentials are passed via systemd `LoadCredential`.
  - **Cert rotation:** `issue-tls-certificate.service` triggers
    `systemctl --no-block try-reload-or-restart patroni.service` (`SIGHUP`),
    reloading both Patroni's REST API TLS and PostgreSQL's SSL configuration
    with zero dropped connections.
  - **Watchdog:** `patroni-watchdog.service` loads `softdog` after hardware udev
    probing settles so systemd keeps exclusive ownership of the hardware
    watchdog (`/dev/watchdog0`, `iTCO_wdt`) while Patroni gets a dedicated
    software watchdog at `/dev/watchdog_patroni` (`0600 patroni:patroni`).
    Patroni runs with `watchdog.mode = "required"` (`safety_margin = 5`, 25s
    timeout vs 30s leader TTL) to fence a hung leader before failover.

## Initial rollout

1. Generate the shared etcd, PostgreSQL, and Patroni REST API passwords
   (encrypted via Clan SOPS):

   ```sh
   clan vars generate acer hoya iris --generator etcd
   clan vars generate iris acer --generator postgres
   clan vars generate iris acer --generator patroni
   ```

2. Commit the generated encrypted variables under `vars/shared/etcd/`,
   `vars/shared/postgres/`, and `vars/shared/patroni/`.
3. Deploy `hoya` and `iris` first, wait until `iris` initializes as the `locker`
   primary (`clan ssh iris -c bash -lc 'patronictl list'`), then deploy `acer`
   to complete the 3-node etcd quorum and join as synchronous standby. Finally,
   enable etcd RBAC (idempotent):

   ```sh
   clan machines update hoya iris --build-host localhost
   clan ssh iris -c bash -lc 'patronictl list'
   clan machines update acer --build-host localhost
   clan ssh iris -c etcd-bootstrap-auth
   ```

## Verification

Open a root shell on `iris` (or `acer` / `hoya`) and export the `root` etcd
credentials to check etcd quorum health and RBAC status:

```sh
clan ssh iris
```

```sh
export ETCDCTL_USER="root:$(</run/secrets/vars/shared/etcd/root-password)"
etcdctl endpoint health --cluster
etcdctl auth status
```

Export the Patroni etcd and REST API credentials in a root shell on `iris` (or
`acer`) to inspect Patroni cluster state (expected: `iris` as `Leader`, `acer`
as `Sync Standby` with `streaming` state):

```sh
export PATRONI_ETCD3_PROTOCOL=https \
  PATRONI_ETCD3_USERNAME=patroni \
  PATRONI_ETCD3_PASSWORD="$(</run/secrets/vars/shared/etcd/patroni-password)" \
  PATRONI_CTL_USERNAME=patroni \
  PATRONI_CTL_PASSWORD="$(</run/secrets/vars/shared/patroni/restapi-password)"
patronictl list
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
(add the service to `SupplementaryGroups = ["tls"]`). PostgreSQL still requires
per-role `scram-sha-256` passwords, while both Patroni's REST API and etcd
require separate `root`-only / `LoadCredential`-protected passwords.

## Planned switchover

In a root shell on `iris` with the Patroni environment variables from
[Verification](#verification) exported, move leadership to `acer` before
maintenance on `iris`:

```sh
patronictl switchover --candidate acer --force
```

To move leadership back to `iris` after a failover or maintenance:

```sh
patronictl switchover --candidate iris --force
```
