# Tang HA (Shared VIP + TPM 1.2-Sealed Keys)

`hoya`, `inga`, `iris`, and `acer` provide a highly available Tang endpoint on
virtual IP **`192.168.1.54:7654`** (restricted to `192.168.1.0/24`) so LUKS2
hosts can unlock unattended via Clevis on single-node reboots while remaining
locked after a full-cluster cold boot.

## Architecture

- **Cold shared Tang keypair (`tang-keys/{sig,exc}.jwk`):** Generated once as a
  shared Clan secret with `deploy = false` (encrypted only to the operator admin
  key, never deployed to any host).
- **Per-host TPM 1.2 hybrid envelope (`tang/{key.sealed,keys.jwe}`):** Because
  TPM 1.2 `tpm_sealdata` has a ~180-byte plaintext limit and Tang's two P-521
  JWKs total ~700 bytes, `tang-seal <machine>` generates a unique 32-byte random
  wrapping key per host, encrypts `sig.jwk` + `exc.jwk` locally into an
  authenticated `A256GCM` JWE (`keys.jwe`), and pipes only the 43-byte wrapping
  key to the host's TPM 1.2 (`tpm_sealdata -z`) to produce `key.sealed`. The
  cold Tang private keys never leave the operator workstation during sealing.
- **Socket-activated server & RAM-only keys:**
  - `tangd.socket` listens on `192.168.1.54:7654` with `FreeBind = true` and
    `Accept = true`, spawning a short-lived, sandboxed `tangd@.service` per HTTP
    request (zero idle RAM).
  - On each request, `tang-unseal.service` checks `/run/tang` (`tmpfs`, mode
    `0750 root:tang`, files `0440 root:tang`). If empty, it unseals `key.sealed`
    via `tpm_unsealdata -z` and decrypts `keys.jwe` directly into `/run/tang`,
    then resets `tang-wipe.timer`.
  - After **2 minutes** of inactivity, `tang-wipe.timer` triggers
    `tang-wipe.service`, removing the unsealed JWKs from `/run/tang` so key
    material vacates RAM when unused.
- **Keepalived VRRP (VRID 54):** Priorities favor lower-memory nodes so
  lightweight thin clients handle Tang while higher-RAM nodes stay free for
  other workloads:
  - `hoya` (~5 GiB): `MASTER`, priority `150`
  - `inga` (~5.5 GiB): `BACKUP`, priority `140`
  - `iris` (~8 GiB): `BACKUP`, priority `120`
  - `acer` (16 GiB): `BACKUP`, priority `100`
  - VRRP health check verifies `tangd.socket` and `tcsd.service` are active and
    `tang-unseal.service` has not failed (ignoring transient `start-limit-hit`
    bursts), so a broken TPM/sealed key yields the VIP to a healthy backup until
    repaired (`systemctl start tang-unseal.service` or
    `systemctl reset-failed tang-unseal.service`), without making HTTP requests
    that would wake `tangd@` or reset `tang-wipe.timer`.

## Provisioning workflow

1. **Generate the cold shared Tang keypair** (once, encrypted only to your admin
   key):

   ```sh
   nix develop . -c clan vars generate hoya --generator tang-keys
   ```

   Verify `vars/shared/tang-keys/{sig,exc}.jwk` exist and have **no** `machines/`
   recipients (`deploy = false`).

2. **Seal the Tang keypair to each host's TPM 1.2** (hosts already have `tcsd`
   and `tpm-tools` via `machine.tpm = "1.2"`):

   ```sh
   for host in hoya inga iris acer; do
     nix develop . -c tang-seal "$host"
   done
   ```

   Verify each host has `vars/per-machine/<host>/tang/{key.sealed,keys.jwe}`.

3. **Commit the generated vars, then deploy the 4 Tang hosts:**

   ```sh
   nix develop . -c clan machines update hoya inga iris acer --build-host localhost
   ```

4. **Verify VIP, socket activation, and RAM wipe:**

   ```sh
   # Confirm VIP ownership (should be on hoya) and advertisement response:
   curl -fsS http://192.168.1.54:7654/adv | jq .

   # Confirm /run/tang was populated on the active node and clears after 2 min:
   nix develop . -c clan ssh hoya -c 'ls -la /run/tang && systemctl list-timers tang-wipe.timer'
   ```
