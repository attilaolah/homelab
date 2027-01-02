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

1. Register the machine in `inventory/data.nix` (`ids`); the number becomes the last octet of `192.168.1.<id>`.
2. Create `machines/<host>/` (`configuration.nix`, `disko.nix`, `facter.json`) and set hardware flags such as `machine.tpm` and `machine.watchdog`.
3. Enrol the host into LUKS: [Enrolling a host into LUKS](../storage/luks_enrolling_host.md), then [Clevis + Tang enrolment](../storage/clevis_tang_enrolment.md).
4. Provision its ACME account: [ACME clients](../pki/acme_clients.md).
5. Join it to Tailscale: [Tailscale](../services/tailscale.md).
