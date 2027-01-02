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

The enabled writer VIP service uses `192.168.1.32`, but `postgres.svc` still resolves to both nodes and does not identify the writer.
Current certificates contain the node hostname and node IP only; `sslmode=verify-full` against `postgres.svc` must fail.
The existing ACME TLS-ALPN challenge binds each node IP, while a writer service name would resolve to the active VIP: independent issuance and renewal on both nodes has not been established.
Do not add a wildcard SAN, disable hostname validation or client certificates, or rely on this endpoint for LiteLLM until a secure, independently renewable explicit `postgres.svc` SAN is implemented and tested on both peers.
Continue using libpq / pgx multi-host connection strings so `sslmode=verify-full` validates each host's real node certificate and automatically routes writes to whichever node is currently primary:

```text
postgresql://<role>:<password>@iris.node.dorn.haus:5432,acer.node.dorn.haus:5432/<db>?target_session_attrs=read-write&sslmode=verify-full&sslrootcert=/etc/ssl/certs/ca-bundle.crt&sslcert=/run/pki/tls/tls.crt&sslkey=/run/pki/tls/tls.key
```

Applications connecting over mTLS need read access to `/run/pki/tls/tls.key` (add the service to `SupplementaryGroups = ["tls"]`).
PostgreSQL still requires per-role `scram-sha-256` passwords, while both Patroni's REST API and etcd require separate `root`-only / `LoadCredential`-protected passwords.

## Writer VIP rollout and validation

Do not publish the VIP in DNS until an independently renewable explicit `postgres.svc` certificate has been issued on both peers and real connections with `sslmode=verify-full` and client certificates have been verified, including rejected wrong names, untrusted CAs and missing client certificates.
Inventory existing `postgres.svc` consumers before changing DNS; the existing name currently serves reads as well as writes.
Before deployment reserve `192.168.1.32` outside the DHCP pool and host reservations, check the live LAN for collisions, and verify VRID 32 is unused on the LAN.
Test both keepalived daemons together in an isolated environment, including independent restarts, packet reception, failures and recovery; separate configuration and PID files do not prove coexistence.
The current local unprivileged namespace test cannot validate the script: host root-owned path components appear as unmapped UID 65534, and keepalived 2.4.3 rejects the root health script as insecure.
Do not treat that result as proof of either production failure or safe VIP operation; run the test with production-equivalent ownership and capabilities before deployment.
The service's pre-start configuration test fails closed when keepalived rejects the health script; investigate any such error rather than disabling script security.
These checks and a multi-host failover test are required; inventory alone cannot prove the address or VRID is free.
After prerequisites are met, plan a reviewed rollout with out-of-band access, healthy etcd quorum, one peer at a time and a rollback; publishing DNS later is not proof of a working TLS identity.
On each host inspect `systemctl status postgres-vip`, its journal, and `ip -4 addr`; compare ownership with the authenticated `patronictl list`.
Start the service on a standby and verify it never acquires the VIP; stop and restart Patroni, test loss of the API and peer connectivity, and confirm the VIP leaves a non-primary and only appears on the elected primary.
Perform a controlled switchover in each direction, verify address ownership and reachability throughout, and repeat with a peer or etcd quorum unavailable; restore all connectivity afterwards.
Expect polling and VRRP convergence delays and existing connections to break; stale routing or duplicate ownership may occur during hangs or partitions.
The VIP check is not fencing; the required Patroni watchdog and leader election are necessary but do not guarantee zero overlap or immediate failover.
Loss of etcd quorum can leave the service unavailable rather than promote a new primary.
This procedure has not been exercised against the live multi-host cluster.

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
