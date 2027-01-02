# Enrolling a host in Clevis + HA Tang

Related: [LUKS overview](luks_overview.md), [Tang](tang.md), [Initrd unlock](luks_initrd_unlock.md), [Enrolling a host](luks_enrolling_host.md), [Index](../index.md).

`modules/tags/luks.nix` enables `boot.initrd.clevisLuksAskpass` (`useTang = true`) and installs `pkgs.clevis` on all hosts.
Because `clevis-luks-askpass` ignores LUKS headers without Clevis tokens and runs in parallel with initrd SSH, hosts can be updated and enrolled one at a time without breaking SSH unlock.
The example host is `acer`.

## Procedure

1. **Deploy the updated initrd (with Clevis askpass) to the target host:**

   ```sh
   clan machines update acer --build-host localhost
   ```

2. **Bind the host's LUKS2 root volume to the HA Tang VIP (`192.168.1.54:7654`):**

   ```sh
   clevis-bind acer
   ```

   `clevis-bind` computes the SHA-256 thumbprint (`thp`) locally from the cold shared Clan secret `tang-keys/sig.jwk` (no TOFU), reads the host's cold `luks/passphrase` locally, pipes it over stdin to `clevis luks bind -k -` on the target host (never writing the passphrase to disk or passing it as a CLI argument), and refuses if an existing Clevis binding is already present.
   Keyslot `0` (`luks/passphrase`) remains intact for emergency SSH/console unlock.

3. **Verify unattended reboot:**

   ```sh
   clan ssh acer -c systemctl reboot
   ```

   Confirm `acer` boots straight into stage-2 without requiring `task unlock`, and verify `clevis luks list -d /dev/disk/by-partlabel/disk-main-b20103bb68db4c76b5ff9f863246ac40-root` shows the `tang '{"url":"http://192.168.1.54:7654"}'` binding.

4. **Verify fallback unlock (optional / recommended on first host):**

   Temporarily stop `tangd.socket` on the active Tang nodes (or test during a Tang outage), reboot `acer`, and confirm `task unlock -- acer` still unlocks stage-1 cleanly over SSH port `2222`.

5. **Roll out to the remaining hosts:**

Repeat steps 1–3 one host at a time for the remaining machines once `acer` is verified.

## Existing bindings and VIP changes

The procedure above is for a host without an existing Clevis binding; `clevis-bind` refuses to replace one.
An existing LUKS token keeps the Tang URL used when it was enrolled, even if inventory and the helper now point to a different VIP.
Before a VIP or subnet change, inventory the actual tokens and their URLs on every affected host, and plan to keep each old URL reachable with the matching Tang keys until its bindings are safely migrated and validated.
Otherwise, ensure a separately verified console or initrd SSH unlock path and the recovery passphrase are available before a reboot, following the physical security precautions in [LUKS overview](luks_overview.md).
Prepare and review a host-by-host binding migration and rollback procedure separately; do not remove a working binding or keyslot on the assumption that running `clevis-bind` will replace it.
Validate the new binding and fallback unlock on a canary before proceeding to other hosts, while preserving a known-working unlock method throughout.
