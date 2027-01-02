# PostgreSQL operations

Related: [PostgreSQL HA architecture](postgres.md), [Rollout conventions](../operations/rollout_conventions.md), [Tasks](../operations/tasks.md), [Index](../index.md).

## Initial rollout

1. Generate the shared etcd, PostgreSQL, and Patroni REST API passwords (encrypted via Clan SOPS):

   ```sh
   clan vars generate acer hoya iris --generator etcd
   clan vars generate iris acer --generator postgres
   clan vars generate iris acer --generator patroni
   ```

2. Commit the generated encrypted variables under `vars/shared/etcd/`, `vars/shared/postgres/`, and `vars/shared/patroni/`.
3. Deploy `hoya` and `iris` first, wait until `iris` initializes as the `locker` primary (`clan ssh iris -c bash -lc 'patronictl list'`), then deploy `acer` to complete the 3-node etcd quorum and join as synchronous standby.
   Finally, enable etcd RBAC (idempotent):

   ```sh
   clan machines update hoya iris --build-host localhost
   clan ssh iris -c bash -lc 'patronictl list'
   task update -- acer
   clan ssh iris -c etcd-bootstrap-auth
   ```

## Verification

Open a root shell on `iris` (or `acer` / `hoya`) and export the `root` etcd credentials to check etcd quorum health and RBAC status:

```sh
clan ssh iris
```

```sh
export ETCDCTL_USER="root:$(</run/secrets/vars/shared/etcd/root-password)"
etcdctl endpoint health --cluster
etcdctl auth status
```

Export the Patroni etcd and REST API credentials in a root shell on `iris` (or `acer`) to inspect Patroni cluster state (expected: `iris` as `Leader`, `acer` as `Sync Standby` with `streaming` state):

```sh
export PATRONI_ETCD3_PROTOCOL=https \
  PATRONI_ETCD3_USERNAME=patroni \
  PATRONI_ETCD3_PASSWORD="$(</run/secrets/vars/shared/etcd/patroni-password)" \
  PATRONI_CTL_USERNAME=patroni \
  PATRONI_CTL_PASSWORD="$(</run/secrets/vars/shared/patroni/restapi-password)"
patronictl list
```

Check the PostgreSQL version and whether it is in recovery as `root` over the local Unix socket:

```sh
clan ssh iris -c psql -U postgres -c 'SELECT version(), pg_is_in_recovery();'
```

## Connecting from applications

No VIP is used.
Clients connect directly with libpq / pgx multi-host connection strings so `sslmode=verify-full` validates each host's real node certificate and automatically routes writes to whichever node is currently primary:

```text
postgresql://<role>:<password>@iris.node.dorn.haus:5432,acer.node.dorn.haus:5432/<db>?target_session_attrs=read-write&sslmode=verify-full&sslrootcert=/etc/ssl/certs/ca-bundle.crt&sslcert=/run/pki/tls/tls.crt&sslkey=/run/pki/tls/tls.key
```

Applications connecting over mTLS need read access to `/run/pki/tls/tls.key` (add the service to `SupplementaryGroups = ["tls"]`).
PostgreSQL still requires per-role `scram-sha-256` passwords, while both Patroni's REST API and etcd require separate `root`-only / `LoadCredential`-protected passwords.

## LAN migration

The inventory-derived `pg_hba` in `modules/tags/postgres/default.nix` is under `bootstrap.dcs`, which only initializes a new cluster.
Deploying a changed inventory does not update `postgresql.pg_hba` in the existing Patroni DCS.
Before moving addresses, inspect the live dynamic configuration with `patronictl show-config` in the authenticated root shell described above, and use `patronictl edit-config` to explicitly update `postgresql.pg_hba` in the DCS.
Plan a temporary overlap for both old and new PostgreSQL replication `/32` addresses and client subnets as needed, preserve the existing rule ordering, TLS and authentication requirements, and coordinate the firewall changes separately.
Confirm the DCS configuration and effective PostgreSQL access on both nodes, including replication and client connections, before removing old entries after the cutover.
Coordinate the DCS change with etcd quorum, certificates, and reachable management access; see [LAN migration planning](../operations/hostnames.md#planning-a-lan-or-vip-migration).

## Planned switchover

In a root shell on `iris` with the Patroni environment variables from [Verification](#verification) exported, move leadership to `acer` before maintenance on `iris`:

```sh
patronictl switchover --candidate acer --force
```

To move leadership back to `iris` after a failover or maintenance:

```sh
patronictl switchover --candidate iris --force
```
