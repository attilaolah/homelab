# LUKS full-disk encryption: overview

Related: [Initrd unlock](luks_initrd_unlock.md), [Enrolling a host](luks_enrolling_host.md), [Clevis + Tang enrolment](clevis_tang_enrolment.md), [Tang](tang.md), [Secret rotation](../security/secret_rotation.md), [Index](../index.md).

All cluster hosts use LUKS2 full-disk encryption on the root partition.
This page covers the goals, disk layout, secrets and threat model; the operational steps live in the linked pages.

## Architecture and history

The initial 10 hosts were migrated to LUKS2 in PR #716 (see [Enrolling a host](luks_enrolling_host.md)).
Their systemd stage-1 initrd provides wired DHCP networking and an OpenSSH server on port `2222` for remote unlock using a non-deployed Clan passphrase secret (see [Initrd unlock](luks_initrd_unlock.md)).

The four-node Keepalived HA Tang cluster uses TPM 1.2-sealed keys behind VIP `192.168.1.54:7654` (see [Tang](tang.md)).
`modules/tags/luks.nix` enables `boot.initrd.clevisLuksAskpass` with `useTang = true`, and `clevis-bind <machine>` binds each LUKS2 root volume to the VIP (see [Clevis + Tang enrolment](clevis_tang_enrolment.md)).
Single-node reboots unlock unattended, while full-cluster cold boots require operator fallback unlock via `task unlock -- <machine>`.

PR #716 removed the legacy OpenBao and `gocryptfs` components; their earlier implementation remains in that PR's git history.
The TPM 1.2 PKI and ACME/Lego stack was later revived without `gocryptfs` (see [PKI overview](../pki/overview.md)).

## Disk layout (`modules/disko.nix`)

All cluster hosts use LUKS2-encrypted root partitions via `modules/disko.nix` (with an optional `pbkdfMemory` override for low-RAM machines):

- `ESP` (`500M`, `EF00`, `vfat`, `/boot`) and `boot` (`1M`, `EF02`, GRUB MBR) remain unencrypted so GRUB loads the kernel and initrd without a local console prompt (`boot.loader.grub.enableCryptodisk` stays `false`).
- `root` (`100%`) is formatted as a LUKS2 volume (`name = "cryptroot"`, `--type luks2`, `--pbkdf argon2id`, `settings.allowDiscards = true`) wrapping the existing Btrfs filesystem and `@root`, `@nix`, and `@home` subvolumes.
- Disko's `passwordFile` points to the Clan partitioning secret (`config.clan.core.vars.generators.luks.files.passphrase.path`) for initial formatting only.
  `settings.keyFile` is intentionally unset so stage-1 always prompts via systemd ask-password at boot.

## Secrets and keys (`modules/tags/luks.nix`)

`modules/tags/all.nix` unconditionally imports `modules/tags/luks.nix` for every machine in the cluster:

- **LUKS passphrase (`luks/passphrase`):**
  - Generated locally with `xkcdpass --numwords 8 --delimiter - --count 1 | tr -d "\n"` (~103 bits of entropy from the EFF long wordlist; still typable at a physical console in an emergency).
  - Declared with `secret = true`, `deploy = false`, and `neededFor = "partitioning"`.
  - Because `deploy = false`, the target machine's age key is never a SOPS recipient and `clan machines update` never deploys it.
  - Because `neededFor = "partitioning"`, `clan machines install` decrypts it on localhost and passes it via `nixos-anywhere --disk-encryption-keys` into the ephemeral kexec RAM filesystem (`/run/partitioning-secrets/...`) solely for `disko` formatting; it is never written to the installed disk.
- **Initrd SSH host key (`initrd-ssh/ssh_host_mldsa44_ed25519_key{,.pub}`):**
  - Hybrid post-quantum `mldsa44-ed25519` key, separate from the stage-2 `/etc/ssh` host key, because the initrd key is embedded unencrypted in the initrd on `/boot`.
  - The private key uses `secret = true`, `deploy = true`, `neededFor = "activation"`, so Clan places it under `/var/lib/sops-nix/activation/...` before both `nixos-install` and `nixos-rebuild switch`, allowing GRUB's `boot.initrd.secrets` to append it to the initrd automatically.
  - The public key uses `secret = false`, `deploy = false`, so it is committed under `vars/per-machine/<machine>/initrd-ssh/ssh_host_mldsa44_ed25519_key.pub/value` and used by `task unlock` to pin the exact initrd host key without TOFU or port-22 key collisions.

## Threat model and limitations

- **Unencrypted `/boot` and initrd SSH host key:** `/boot` (including the initrd and its embedded `initrd-ssh` host key) is intentionally unencrypted so GRUB can boot unattended without a console prompt.
  Pinning the `initrd-ssh` public key prevents casual MITM and port-22 host-key collisions, but does **not** protect against an evil-maid attacker who previously had physical access to `/boot`.
  LUKS2 full-disk encryption still protects all data at rest against offline disk theft or hardware disposal, which is strictly stronger than an unencrypted root partition.
- **Emergency-fallback role of SSH unlock:** With Clevis/Tang handling normal unattended reboots, remote SSH unlock via `task unlock` is meant strictly as an emergency fallback—used only when the operator can physically verify on-site that the machine and its enclosure have not been tampered with.
- **RAM installer enrollment (`boot-ram-installer`):** `boot-ram-installer` is an emergency/enrollment helper used only on the trusted LAN while reimaging **one machine at a time**.
  Under that constraint, verifying that the target IP responds with hostname `ram-installer` before running `clan machines install` is sufficient.
