# Enrolling a host into LUKS

Related: [LUKS overview](luks_overview.md), [Initrd unlock](luks_initrd_unlock.md), [Clevis + Tang enrolment](clevis_tang_enrolment.md), [Hostnames](../operations/hostnames.md), [Rollout conventions](../operations/rollout_conventions.md), [Index](../index.md).

This is the Phase 1 / 2 procedure, using `acer` as the worked example.

## Hardware and state notes for `acer`

- **Disk:** `/dev/disk/by-id/mmc-BGND3R_0xc6e4eee3` (~31 GB eMMC, `sdhci_pci` / `mmcblk`, already detected via `machines/acer/facter.json`).
- **RAM:** 16 GiB (ample for default LUKS2 Argon2id parameters).
- **Wired NIC:** ASIX AX88179 USB 3.0 Gigabit Ethernet (`enp0s20f0u3`), driver `ax88179_178a` on `xhci_pci`, no extra firmware required.
- **Watchdog:** `machine.watchdog` (in `modules/machine.nix`) only sets stage-2 `systemd.settings.Manager.RuntimeWatchdogSec`, so the watchdog does not fire while waiting in initrd for unlock.
- **Hardware flags and state:** Hardware flags (`machine.laptop`, `machine.tpm`, `machine.watchdog`) live in `machines/<host>/configuration.nix`.
  Existing Clan vars (`openssh`, SOPS age key, `tpm-owner-auth`, shared Tailscale auth key) are restored automatically on install.

## Procedure

1. **Verify host configuration:**
   - LUKS2 encryption is enabled unconditionally for all hosts via `modules/disko.nix` and `modules/tags/luks.nix` (imported by `modules/tags/all.nix`).
   - Confirm `machines/<host>/disko.nix` points to the host's disk ID (and sets `pbkdfMemory` if the host has limited RAM).
   - Confirm `machines/<host>/configuration.nix` lists the wired NIC driver(s) in `boot.initrd.availableKernelModules` and any applicable `machine.*` flags.
2. **Validate configuration locally:**
   - Format and lint changed files (`alejandra`, `prettier`, `shellcheck`).
   - Verify the NixOS configuration for `acer` evaluates and builds cleanly (`nix build .#nixosConfigurations.acer.config.system.build.toplevel`).
3. **Generate and verify Clan secrets for `acer`:**
   - Run `clan vars generate acer`.
   - Verify `vars/per-machine/acer/luks/passphrase` does **not** include `acer` as a SOPS recipient (`deploy = false`), and that `vars/per-machine/acer/initrd-ssh/ssh_host_mldsa44_ed25519_key.pub/value` exists.
   - Commit the generated vars and config changes before wiping the disk.
4. **Wipe and reinstall `acer`:**
   - Always use the GRUB-staged RAM installer rather than `kexec` (upstream `kexec` hangs across multiple cluster hosts, including both coreboot and legacy BIOS machines):

     ```sh
     boot-ram-installer acer
     ```

     This copies the minimal `ram-installer` kernel and squashfs initrd to `acer:/boot/ram-installer/`, appends a GRUB menuentry, schedules a one-shot `grub-reboot` (`next_entry`), and reboots `acer` into RAM with its disk unmounted.
     (If anything fails, power-cycling boots back into the normal OS.)

   - Once `acer` is up in RAM (`ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@192.168.1.122 hostname` prints `ram-installer`), run the install skipping `kexec`:

     ```sh
     clan machines install acer --phases disko,install,reboot --build-on local
     ```

5. **Unlock and verify:**
   - After reboot, `acer` stops in initrd listening on `192.168.1.122:2222`.
   - Run `task unlock -- acer` and confirm it unlocks and boots into stage-2.
   - Verify over `clan ssh acer`:
     - `lsblk -f` and `cryptsetup status cryptroot` confirm LUKS2 root with `allow_discards`.
     - `luks/passphrase` is absent from `/run/secrets` and `/var/lib/sops-nix`.
     - Core services (`sshd`, `tailscaled`) are healthy.
     - Remove the stale offline Tailscale node in the Tailscale Admin Console and rename `<host>-1` back to `<host>` (see [Tailscale](../services/tailscale.md)).
   - Reboot `acer` once more and verify manual `ssh -tt -p 2222 root@192.168.1.122 /bin/systemd-tty-ask-password-agent --watch` unlock works as well.

## Next step

Once the host unlocks over SSH, continue with [Clevis + Tang enrolment](clevis_tang_enrolment.md) for unattended reboots.
