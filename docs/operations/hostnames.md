# Hostnames and adding a host

Related: [Rollout conventions](rollout_conventions.md), [Enrolling a host into LUKS](../storage/luks_enrolling_host.md), [ACME clients](../pki/acme_clients.md), [Index](../index.md).

## Naming

Clan-managed hosts are currently assigned four-letter hostnames based on the following DuckDB query:

```sql
SELECT DISTINCT canonical_scientific_name
  FROM col_name_usage AS main
  WHERE length(canonical_scientific_name) = 4
  ORDER BY (
      SELECT count(*)
      FROM col_name_usage AS sub
      WHERE sub.canonical_scientific_name ^@ (main.canonical_scientific_name || ' ')
  ) DESC LIMIT 20;
```

Currently it results in the following names, in order:

- rosa
- acer
- iris
- ilex
- unio
- aloe
- aria
- inga
- hoya
- sida
- nola
- sasa
- geum
- agra
- disa
- pero
- eois
- gari
- musa
- rhus

The first ten are in use; pick the next unused name from the list.

## Adding a host

1. Register the machine in `inventory/data.nix` (`ids`); the number becomes the last octet of its inventory LAN address (currently `192.168.1.<id>`).
2. Create `machines/<host>/` (`configuration.nix`, `disko.nix`, `facter.json`) and set hardware flags such as `machine.tpm` and `machine.watchdog`.
3. Enrol the host into LUKS: [Enrolling a host into LUKS](../storage/luks_enrolling_host.md), then [Clevis + Tang enrolment](../storage/clevis_tang_enrolment.md).
4. Provision its ACME account: [ACME clients](../pki/acme_clients.md).
5. Join it to Tailscale: [Tailscale](../services/tailscale.md).

The LAN prefix, router, subnet, and service VIP suffixes are defined in `inventory/data.nix` and used to generate node addresses, service configuration, and DNS records.

## Planning a LAN or VIP migration

Changing inventory is not a network migration, and the following is a planning checklist, not a tested cutover procedure.
Plan a maintenance window, rollback, and verified console or other out-of-band access before changing addresses.
Changing inventory also changes Clan deploy targets and helper target addresses immediately, while hosts may still be reachable only at their old DHCP addresses.
Arrange a separately verified reachable management path or temporary deploy-target override before the edit; do not assume inventory-derived commands can reach hosts during the transition.

Coordinate router addressing, routing, firewall rules, DNS, DHCP scope and each host's DHCP reservation with inventory, including both old and new networks during any planned overlap.
Reserve service VIPs outside DHCP pools and host reservations, check for collisions, and ensure VRRP peers and clients can reach the intended VIPs.
Review fixed addresses in configuration, clients, initrds, external systems, and documentation: addresses shown elsewhere describe the current deployment or historical events, not values updated automatically by inventory.
Plan and verify etcd quorum, PostgreSQL replication, DNS resolution, service listeners, and client reachability at each stage rather than moving all nodes at once.

Existing intermediate CA certificates retain their original IP name constraints even after changing inventory; explicitly reissue intermediates with the intended constraints and rotate affected leaf certificates, coordinating trust and overlap for the transition (see [Intermediate rotation](../pki/intermediate_rotation.md)).
An intermediate constrained to only the new subnet cannot issue valid certificates for old-subnet IP identities during an overlap; plan certificate coverage and validation for both sides before cutover.
Patroni's existing DCS retains its bootstrap `pg_hba` rules, including old replication IPs and the old LAN subnet, until explicitly edited (see [PostgreSQL operations](../services/postgres_operations.md#lan-migration)).

Existing Clevis bindings retain their enrolled Tang URL, not the inventory's new VIP.
Keep the old endpoint reachable with the correct Tang keys until each binding has been safely migrated and validated, or arrange and verify an independent unlock path before any reboot.
The `clevis-bind` helper refuses an existing binding and is not a replacement procedure; see [Clevis + Tang enrolment](../storage/clevis_tang_enrolment.md#existing-bindings-and-vip-changes).
