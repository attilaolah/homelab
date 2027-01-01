# LUKS full-disk encryption

This document describes the cluster-wide transition to LUKS2 full-disk encryption
and the per-host migration workflow, starting with `acer`.

## Goals and phases

The transition is broken into four phases so each piece can be verified before
adding the next:

1. **LUKS2 + initrd SSH unlock (`acer` first).** Re-partition a single host with
   Disko so its root partition is LUKS2-encrypted (leaving the FAT32 ESP `/boot`
   unencrypted). Boot into systemd stage-1 with the host's wired NIC driver,
   DHCPv4 networking, and an initrd OpenSSH server on port `2222` (with
   `DisableForwarding yes`, leaving interactive shell access available for
   remote stage-1 debugging). Unlock remotely using
   `task unlock -- <machine>` (which runs
   `systemd-tty-ask-password-agent --watch` over SSH) or manual `ssh -p 2222`
   backed by a non-deployed Clan passphrase secret.
2. **Host-by-host cluster rollout.** Convert the remaining hosts one at a time,
   stripping old service tags as hosts are migrated so we can selectively add
   services back on top of LUKS. (Completed for all 10 hosts in PR #716.)
3. **In-cluster HA Tang + Clevis unattended unlock (`acer` first).** Run a
   4-node Keepalived HA Tang cluster behind VIP `192.168.1.54:7654` with
   TPM 1.2-sealed keys (see [`docs/tang.md`](tang.md)), enable
   `boot.initrd.clevisLuksAskpass` with `useTang = true` in
   `modules/tags/luks.nix`, and bind each host's LUKS2 root volume to the VIP
   via `clevis-bind <machine>` (starting with `acer`). Single-node reboots then
   unlock unattended while full-cluster cold boots still require operator
   fallback unlock via `task unlock -- <machine>`.
4. **Future hardening (optional).** If needed later, replace the single shared
   VIP pin with a Clevis SSS threshold pin across multiple independent Tang
   servers. The legacy double-encryption and PKI components (TPM 1.2 PKI,
   OpenBao, ACME/Lego, and `gocryptfs`) were removed in PR #716 so the cluster
   can adopt Clan's built-in PKI support; any component needed later can be
   restored from that PR's git history.

## Architecture

### Disk layout (`modules/disko.nix`)

All cluster hosts use LUKS2-encrypted root partitions via `modules/disko.nix`
(with an optional `pbkdfMemory` override for low-RAM machines):

- `ESP` (`500M`, `EF00`, `vfat`, `/boot`) and `boot` (`1M`, `EF02`, GRUB MBR)
  remain unencrypted so GRUB loads the kernel and initrd without a local console
  prompt (`boot.loader.grub.enableCryptodisk` stays `false`).
- `root` (`100%`) is formatted as a LUKS2 volume (`name = "cryptroot"`,
  `--type luks2`, `--pbkdf argon2id`, `settings.allowDiscards = true`) wrapping
  the existing Btrfs filesystem and `@root`, `@nix`, and `@home` subvolumes.
- Disko's `passwordFile` points to the Clan partitioning secret
  (`config.clan.core.vars.generators.luks.files.passphrase.path`) for initial
  formatting only. `settings.keyFile` is intentionally unset so stage-1 always
  prompts via systemd ask-password at boot.

### Secrets and keys (`modules/tags/luks.nix`)

`modules/tags/all.nix` unconditionally imports `modules/tags/luks.nix` for every
machine in the cluster:

- **LUKS passphrase (`luks/passphrase`):**
  - Generated locally with
    `xkcdpass --numwords 8 --delimiter - --count 1 | tr -d "\n"` (~103 bits of
    entropy from the EFF long wordlist; still typable at a physical console in
    an emergency).
  - Declared with `secret = true`, `deploy = false`, and
    `neededFor = "partitioning"`.
  - Because `deploy = false`, the target machine's age key is never a SOPS
    recipient and `clan machines update` never deploys it.
  - Because `neededFor = "partitioning"`, `clan machines install` decrypts it on
    localhost and passes it via `nixos-anywhere --disk-encryption-keys` into the
    ephemeral kexec RAM filesystem (`/run/partitioning-secrets/...`) solely for
    `disko` formatting; it is never written to the installed disk.
- **Initrd SSH host key (`initrd-ssh/ssh_host_mldsa44_ed25519_key{,.pub}`):**
  - Hybrid post-quantum `mldsa44-ed25519` key, separate from the stage-2
    `/etc/ssh` host key, because the initrd key is embedded unencrypted in the
    initrd on `/boot`.
  - The private key uses `secret = true`, `deploy = true`,
    `neededFor = "activation"`, so Clan places it under
    `/var/lib/sops-nix/activation/...` before both `nixos-install` and
    `nixos-rebuild switch`, allowing GRUB's `boot.initrd.secrets` to append it
    to the initrd automatically.
  - The public key uses `secret = false`, `deploy = false`, so it is committed
    under
    `vars/per-machine/<machine>/initrd-ssh/ssh_host_mldsa44_ed25519_key.pub/value`
    and used by `task unlock` to pin the exact initrd host key without TOFU or
    port-22 key collisions.

### Initrd networking and SSH

`modules/tags/luks.nix` configures systemd stage-1 networking and SSH:

- `boot.initrd.network.flushBeforeStage2 = true` so stage-2 `systemd-networkd`
  starts cleanly (including IPv6 and mDNS).
- `boot.initrd.systemd.network`:
  - `enable = true`
  - `wait-online.anyInterface = true` (needed later when Clevis waits on
    `network-online.target`, and safe on multi-NIC hosts)
  - A network unit matching wired Ethernet
    (`matchConfig = { Type = "ether"; Kind = "!*"; };`) with
    `networkConfig.DHCP = "ipv4"`. Matching by type instead of interface name
    avoids breakage if a USB NIC is moved to another port.
- `boot.initrd.network.ssh`:
  - `enable = true`, `port = 2222`
  - `hostKeys` pointing to the machine's `initrd-ssh` activation secret
  - `authorizedKeys` inherited from `users.users.root.openssh.authorizedKeys`
    (already populated by `inventory/instances/sshd.nix`)
  - `extraConfig`:
    ```text
    DisableForwarding yes
    ```
    (`ForceCommand` is intentionally omitted so an operator can still open a
    stage-1 shell over port `2222` to inspect `journalctl` or block devices if
    boot stalls before the passphrase prompt.)
- Per-machine NIC kernel modules live in each machine's `configuration.nix` via
  `boot.initrd.availableKernelModules` to keep initrds minimal.

### Local unlock helper (`task unlock`)

Exposed via `Taskfile.yaml` (`task unlock -- <machine>`), backed by the
`overlays/unlock_host/` Nix package (`UNLOCK_HOST` in `devShells.default`):

1. Resolves `<machine>` to its LAN IPv4 address from `inventory/data.nix`.
2. Loads the machine's initrd SSH public host key from
   `vars/per-machine/<machine>/initrd-ssh/ssh_host_mldsa44_ed25519_key.pub/value`
   into a temporary `known_hosts` file with strict host-key checking.
3. Decrypts `luks/passphrase` locally with
   `clan vars get <machine> luks/passphrase` in memory (never written to disk or
   passed as a CLI argument).
4. Opens a PTY to
   `ssh -tt -p 2222 root@<ip> 'exec /bin/systemd-tty-ask-password-agent --watch'`,
   waits for the `systemd-tty-ask-password-agent` prompt, sends the passphrase,
   and waits for the initrd SSH session to close as stage-1 switches root.

Manual fallback if `task unlock` is unavailable (run from the repository's
`direnv` shell):

```sh
clan vars get <machine> luks/passphrase
ssh -tt -p 2222 root@<machine-ip> /bin/systemd-tty-ask-password-agent --watch
```

### Threat model and limitations

- **Unencrypted `/boot` and initrd SSH host key:** `/boot` (including the initrd
  and its embedded `initrd-ssh` host key) is intentionally unencrypted so GRUB can
  boot unattended without a console prompt. Pinning the `initrd-ssh` public key
  prevents casual MITM and port-22 host-key collisions, but does **not** protect
  against an evil-maid attacker who previously had physical access to `/boot`.
  LUKS2 full-disk encryption still protects all data at rest against offline
  disk theft or hardware disposal, which is strictly stronger than an
  unencrypted root partition.
- **Emergency-fallback role of SSH unlock:** With Clevis/Tang handling normal
  unattended reboots, remote SSH unlock via `task unlock` is meant strictly as
  an emergency fallback—used only when the operator can physically verify
  on-site that the machine and its enclosure have not been tampered with.
- **RAM installer enrollment (`boot-ram-installer`):** `boot-ram-installer` is
  an emergency/enrollment helper used only on the trusted LAN while reimaging
  **one machine at a time**. Under that constraint, verifying that the target IP
  responds with hostname `ram-installer` before running `clan machines install`
  is sufficient.

## Enrolling a host (Phase 1 / 3, e.g. `acer`)

### Hardware and state notes for `acer`

- **Disk:** `/dev/disk/by-id/mmc-BGND3R_0xc6e4eee3` (~31 GB eMMC, `sdhci_pci` /
  `mmcblk`, already detected via `machines/acer/facter.json`).
- **RAM:** 16 GiB (ample for default LUKS2 Argon2id parameters).
- **Wired NIC:** ASIX AX88179 USB 3.0 Gigabit Ethernet (`enp0s20f0u3`), driver
  `ax88179_178a` on `xhci_pci`, no extra firmware required.
- **Watchdog:** `machine.watchdog` (in `modules/machine.nix`) only sets stage-2
  `systemd.settings.Manager.RuntimeWatchdogSec`, so the watchdog does not fire
  while waiting in initrd for unlock.
- **Hardware flags and state:** Hardware flags (`machine.laptop`, `machine.tpm`,
  `machine.watchdog`) live in `machines/<host>/configuration.nix`. Existing Clan
  vars (`openssh`, SOPS age key, `tpm-owner-auth`, shared Tailscale auth key)
  are restored automatically on install.

### Step-by-step procedure

1. **Verify host configuration:**
   - LUKS2 encryption is enabled unconditionally for all hosts via
     `modules/disko.nix` and `modules/tags/luks.nix` (imported by
     `modules/tags/all.nix`).
   - Confirm `machines/<host>/disko.nix` points to the host's disk ID (and sets
     `pbkdfMemory` if the host has limited RAM).
   - Confirm `machines/<host>/configuration.nix` lists the wired NIC driver(s)
     in `boot.initrd.availableKernelModules` and any applicable `machine.*`
     flags.
2. **Validate configuration locally:**
   - Format and lint changed files (`alejandra`, `prettier`, `shellcheck`).
   - Verify the NixOS configuration for `acer` evaluates and builds cleanly
     (`nix build .#nixosConfigurations.acer.config.system.build.toplevel`).
3. **Generate and verify Clan secrets for `acer`:**
   - Run `clan vars generate acer`.
   - Verify `vars/per-machine/acer/luks/passphrase` does **not** include `acer`
     as a SOPS recipient (`deploy = false`), and that
     `vars/per-machine/acer/initrd-ssh/ssh_host_mldsa44_ed25519_key.pub/value`
     exists.
   - Commit the generated vars and config changes before wiping the disk.
4. **Wipe and reinstall `acer`:**
   - Always use the GRUB-staged RAM installer rather than `kexec` (upstream
     `kexec` hangs across multiple cluster hosts, including both coreboot and
     legacy BIOS machines):
     ```sh
     boot-ram-installer acer
     ```
     This copies the minimal `ram-installer` kernel and squashfs initrd to
     `acer:/boot/ram-installer/`, appends a GRUB menuentry, schedules a
     one-shot `grub-reboot` (`next_entry`), and reboots `acer` into RAM with
     its disk unmounted. (If anything fails, power-cycling boots back into the
     normal OS.)
   - Once `acer` is up in RAM
     (`ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@192.168.1.122 hostname`
     prints `ram-installer`), run the install skipping `kexec`:
     ```sh
     clan machines install acer --phases disko,install,reboot --build-on local
     ```
5. **Unlock and verify:**
   - After reboot, `acer` stops in initrd listening on `192.168.1.122:2222`.
   - Run `task unlock -- acer` and confirm it unlocks and boots into stage-2.
   - Verify over `clan ssh acer`:
     - `lsblk -f` and `cryptsetup status cryptroot` confirm LUKS2 root with
       `allow_discards`.
     - `luks/passphrase` is absent from `/run/secrets` and `/var/lib/sops-nix`.
     - Core services (`sshd`, `tailscaled`) are healthy.
     - Remove the stale offline Tailscale node in the Tailscale Admin Console
       and rename `<host>-1` back to `<host>`.
   - Reboot `acer` once more and verify manual
     `ssh -tt -p 2222 root@192.168.1.122 /bin/systemd-tty-ask-password-agent --watch`
     unlock works as well.

## Enrolling a host in Clevis + HA Tang (e.g. `acer`)

`modules/tags/luks.nix` enables `boot.initrd.clevisLuksAskpass` (`useTang = true`)
and installs `pkgs.clevis` on all hosts. Because `clevis-luks-askpass` ignores
LUKS headers without Clevis tokens and runs in parallel with initrd SSH, hosts
can be updated and enrolled one at a time without breaking SSH unlock.

1. **Deploy the updated initrd (with Clevis askpass) to the target host:**

   ```sh
   clan machines update acer --build-host localhost
   ```

2. **Bind the host's LUKS2 root volume to the HA Tang VIP (`192.168.1.54:7654`):**

   ```sh
   clevis-bind acer
   ```

   `clevis-bind` computes the SHA-256 thumbprint (`thp`) locally from the cold
   shared Clan secret `tang-keys/sig.jwk` (no TOFU), reads the host's cold
   `luks/passphrase` locally, pipes it over stdin to `clevis luks bind -k -` on
   the target host (never writing the passphrase to disk or passing it as a CLI
   argument), and refuses if an existing Clevis binding is already present.
   Keyslot `0` (`luks/passphrase`) remains intact for emergency SSH/console
   unlock.

3. **Verify unattended reboot:**

   ```sh
   clan ssh acer -c systemctl reboot
   ```

   Confirm `acer` boots straight into stage-2 without requiring `task unlock`,
   and verify `clevis luks list -d /dev/disk/by-partlabel/disk-main-b20103bb68db4c76b5ff9f863246ac40-root`
   shows the `tang '{"url":"http://192.168.1.54:7654"}'` binding.

4. **Verify fallback unlock (optional / recommended on first host):**

   Temporarily stop `tangd.socket` on the active Tang nodes (or test during a
   Tang outage), reboot `acer`, and confirm `task unlock -- acer` still unlocks
   stage-1 cleanly over SSH port `2222`.

5. **Roll out to the remaining hosts:**

   Repeat steps 1–3 one host at a time for the remaining machines once `acer` is
   verified.
