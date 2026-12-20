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
   remote stage-1 debugging). Unlock remotely using a local
   `unlock-host <machine>` helper (which runs
   `systemd-tty-ask-password-agent --watch` over SSH) or manual `ssh -p 2222`
   backed by a non-deployed Clan passphrase secret.
2. **Clevis + temporary workstation Tang (`acer`).** Enable
   `boot.initrd.clevisLuksAskpass` with `useTang = true` (matching the
   workstation `home` configuration), bind `acer`'s LUKS2 header to an on-demand
   Tang server managed on the operator workstation, and verify both automatic
   unlock (Tang running) and SSH fallback (Tang stopped).
3. **Host-by-host cluster rollout.** Convert the remaining hosts one at a time,
   stripping old service tags as hosts are migrated so we can selectively add
   services back on top of LUKS.
4. **In-cluster Shamir-shared Clevis/Tang and stack simplification (future).**
   Run Tang servers on a subset of cluster nodes and rebind each machine's LUKS2
   header with a Clevis SSS threshold pin across those Tang servers. Single-node
   reboots then unlock unattended using surviving peers, while a full-cluster
   cold boot cannot reach threshold and still requires manual operator unlock.
   Once the fleet runs on LUKS + Clevis/Tang (protecting against physical
   removal of machines from the cluster), we can drop double-encryption and
   legacy PKI layers: `gocryptfs`, OpenBao, ACME/Lego, and TPM 1.2 PKI in favor
   of Clan's built-in PKI support.

## Architecture

### Disk layout (`modules/disko.nix`)

To support converting hosts one at a time, `modules/disko.nix` accepts an
optional `luks ? false` flag (defaulting to `false` so unconverted hosts remain
unchanged). When `luks = true`:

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

### Secrets and keys (`modules/tags/luks/`)

Machines opting into LUKS are added to `tags.luks` in `inventory/data.nix`,
which automatically imports `modules/tags/luks/`:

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
    and used by `unlock-host` to pin the exact initrd host key without TOFU or
    port-22 key collisions.

### Initrd networking and SSH

`modules/tags/luks/` configures systemd stage-1 networking and SSH:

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

### Local unlock helper (`unlock-host`)

Exposed as a package and included in `devShells.default` via
`overlays/unlock_host/`:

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

Manual fallback if `unlock-host` is unavailable:

```sh
clan vars get <machine> luks/passphrase
ssh -tt -p 2222 root@<machine-ip> /bin/systemd-tty-ask-password-agent --watch
```

## Converting `acer` (Phase 1)

### Hardware and state notes for `acer`

- **Disk:** `/dev/disk/by-id/mmc-BGND3R_0xc6e4eee3` (~31 GB eMMC, `sdhci_pci` /
  `mmcblk`, already detected via `machines/acer/facter.json`).
- **RAM:** 16 GiB (ample for default LUKS2 Argon2id parameters).
- **Wired NIC:** ASIX AX88179 USB 3.0 Gigabit Ethernet (`enp0s20f0u3`), driver
  `ax88179_178a` on `xhci_pci`, no extra firmware required.
- **Watchdog:** `modules/tags/watchdog.nix` only sets stage-2
  `systemd.settings.Manager.RuntimeWatchdogSec`, so the watchdog does not fire
  while waiting in initrd for unlock.
- **Tags and state:** The `acme` service tag is removed from `acer` for now,
  keeping hardware tags (`laptop`, `tpm12`, `watchdog`) plus `luks`. Existing
  Clan vars (`openssh`, SOPS age key, `tpm/ca.{key,crt}`, shared Tailscale auth
  key) are restored automatically on install.

### Step-by-step procedure

1. **Add repo configuration:**
   - Extend `modules/disko.nix` with optional `luks ? false` support.
   - Create `modules/tags/luks/` with the `luks` and `initrd-ssh` Clan
     generators, initrd networking, initrd SSH on port `2222`, and an assertion
     that the machine's Disko root partition is LUKS-encrypted.
   - Enable `luks = true` in `machines/acer/disko.nix`, add `ax88179_178a` and
     `xhci_pci` to `boot.initrd.availableKernelModules` in
     `machines/acer/configuration.nix`, remove `acer` from `tags.acme`, and add
     `"acer"` to `tags.luks` in `inventory/data.nix`.
   - Add `overlays/unlock_host/` and wire `unlock-host` into `flake.nix`
     (`overlays`, `packages`, and `devShells.default`).
2. **Validate configuration locally:**
   - Format and lint changed files (`alejandra`, `prettier`, `shellcheck`).
   - Verify the NixOS configuration for `acer` evaluates and builds cleanly
     (`rom build .#nixosConfigurations.acer.config.system.build.toplevel`).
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
   - Run `unlock-host acer` and confirm it unlocks and boots into stage-2.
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

## Preparing for Phase 2 (Clevis + temporary Tang)

Once Phase 1 is verified on `acer`:

1. Enable Clevis askpass in `modules/tags/luks/`:
   ```nix
   boot.initrd.clevisLuksAskpass = {
     enable = true;
     useTang = true;
   };
   ```
   and install `pkgs.clevis` (or invoke it ephemerally) for binding.
2. Deploy with `clan machines update --build-host localhost acer`.
3. Start the temporary on-demand Tang server on `home` and bind `acer`'s LUKS2
   partition:
   ```sh
   clevis luks bind -d /dev/disk/by-partlabel/disk-main-b20103bb68db4c76b5ff9f863246ac40-root tang '{"url":"http://<tang-host>:<port>"}'
   ```
4. Test both reboot paths:
   - Tang server up -> unattended unlock without SSH intervention.
   - Tang server stopped -> falls back cleanly to `unlock-host acer` / SSH port
     `2222`.
