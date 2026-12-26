# TODO

Follow-up security rotations and cleanup items after migrating the initial 10
hosts to LUKS2 full-disk encryption.

## Post-LUKS secret rotation

The initial 10 hosts (`acer`, `aloe`, `aria`, `hoya`, `ilex`, `inga`, `iris`,
`rosa`, `sida`, `unio`) previously stored their SOPS machine age private key
(`/var/lib/sops-nix/key.txt`) in cleartext on unencrypted disks that were
repartitioned without shredding. Runtime secrets themselves (`openssh`,
`user-password-root`, `tailscale`, etc.) are decrypted into RAM (`/run/secrets`),
not written to disk—however, because the encrypted SOPS ciphertexts are stored
in git and `/nix/store`, recovering an old `/var/lib/sops-nix/key.txt` from
unshredded blocks would allow decrypting any secret ever encrypted to that
machine's age key.

Rotate the **machine age keys first**, then rotate every secret that was
encrypted to them (`luks/passphrase`, `openssh-ca`, and `tpm-owner-auth` use
`deploy = false` and were never encrypted to any machine key, so they do not
need rotation):

- [x] **1. Machine SOPS age keys (`sops/machines/<host>/key.json`)**
  - Completed in PR #722 (see [Security](security.md)): rotated the operator age
    key and all 10 machine SOPS age keys to post-quantum hybrid (`age1pq1…`)
    keys, deployed the new machine keys onto the LUKS-encrypted disks, rotated
    all secrets onto the new `ky1024_cv448` GPG encryption subkey (with fresh
    DEKs), and added a `no-classical-age-keys` `prek` hook.
  - Note: upstream Clan tracking for post-quantum hybrid age keys
    ([clan-core#7338](https://git.clan.lol/clan/clan-core/pulls/7338),
    [clan-core#8483](https://git.clan.lol/clan/clan-core/issues/8483)) only
    affects Clan's native `age` backend; the `sops` backend already supports
    `age1pq1…` keys cleanly.

- [x] **2. Root passwords (`user-password-root`)**
  - Regenerated for all 10 migrated hosts (`acer`, `aloe`, `aria`, `hoya`,
    `ilex`, `inga`, `iris`, `rosa`, `sida`, `unio`) with
    `clan vars generate <host> --generator user-password-root --regenerate` and
    deployed sequentially with `clan machines update <host> --build-host localhost`.

- [x] **3. SSH host keys (`openssh` and `openssh-cert`)**
  - Regenerated host keys (and automatically re-signed `openssh-cert` using
    `openssh-ca`, which has `deploy = false` and was never encrypted to any
    machine key) for all 10 migrated hosts with
    `clan vars generate <host> --generator openssh --regenerate`, deployed
    sequentially with `clan machines update <host> --build-host localhost`, and
    refreshed `~/.ssh/known_hosts`.

- [ ] **4. Shared Tailscale auth key (`tailscale/auth-key`)**
  - Rotate the pre-LUKS reusable Tailscale auth key
    (`clan vars generate iris --generator tailscale --regenerate`), deploy
    sequentially to all 10 hosts, and revoke the old auth key in the Tailscale
    Admin Console.
  - Confirm no stale pre-LUKS node entries remain authorized in the Tailscale
    Admin Console (their old `/var/lib/tailscale/tailscaled.state` node keys
    lived in cleartext on the pre-LUKS disks).

- [ ] **5. Cloudflare API token (`caddy-cloudflare`)**
  - Although rolled once during PR #716, the token is still encrypted to the
    pre-LUKS `aria` and `ilex` machine age keys. Rotate it once more (and revoke
    the previous token) after rotating the `aria` and `ilex` machine SOPS age
    keys in step 1 (see [Caddy HTTPS](caddy.md)).

- [ ] **6. Initrd SSH host keys (`initrd-ssh`)**
  - Added in PR #716 before PR #722 rotated the machine age keys, so all 10
    `initrd-ssh/ssh_host_mldsa44_ed25519_key` private keys were encrypted to the
    old classical machine age keys in git history.
  - Regenerate for all 10 hosts
    (`clan vars generate <host> --generator initrd-ssh --regenerate`) and deploy
    sequentially with `clan machines update <host> --build-host localhost`
    (`unlock-host` automatically pins the regenerated `.pub` files).

- [ ] **7. HA Tang keys and Clevis bindings (`tang-keys`, `tang/{key.sealed,keys.jwe}`,
      and LUKS Clevis slots)**
  - Added in PR #718 before PR #722, so `tang/{key.sealed,keys.jwe}` on `acer`,
    `hoya`, `inga`, and `iris` were encrypted to the old classical machine age
    keys in git history.
  - Low risk for a disposed disk alone (unsealing `key.sealed` requires that
    host's physical TPM 1.2), but if a Tang host's hardware/TPM and unshredded
    disk are stolen together, `tpm_unsealdata -z` (no PCR binding) could unseal
    the pre-#722 blobs from git history and recover the shared `tang-keys`.
  - To close that path fully, rotate `tang-keys`
    (`clan vars generate hoya --generator tang-keys --regenerate`), clear and
    re-seal `tang/{key.sealed,keys.jwe}` on `acer`, `hoya`, `inga`, and `iris`
    via `tang-seal`, deploy sequentially, and re-bind Clevis on all bound hosts
    (`clevis luks unbind` + `clevis-bind`).

## Future upgrades

- [ ] **Post-quantum hybrid SSH CA and host keys (`mldsa44-ed25519`)**
  - OpenSSH 10.6p2 supports `mldsa44-ed25519` CA keys, host keys, and
    certificates (and already uses `mlkem768x25519-sha256` key exchange by
    default), but `clan-core`'s `sshd` service currently hardcodes `ed25519` for
    `openssh-ca`, `openssh`, and `openssh-cert` and has no open issue or PR yet
    on `git.clan.lol/clan/clan-core`.
  - Upgrade both `openssh-ca` (currently `ssh-ed25519`) and per-host keys/certs
    once upstream supports it (or open an upstream feature request/PR).

- [ ] **Upstream `clan ssh` exit-status and TTY quirks**
  - In `clan-core` (`pkgs/clan-cli/clan_lib/ssh/remote.py`), `Remote.interactive_ssh()`
    runs `subprocess.run(..., check=False)` and only checks `returncode` when
    password authentication (`sshpass`) is used—key-based `clan ssh -c ...`
    invocations silently exit `0` even when the remote command fails. It also
    always allocates a TTY (`ssh -t`), which is unsuitable for clean binary/text
    stdin piping.
  - Because of this, non-interactive helpers that rely on exit codes or piped
    stdin (such as `clevis-bind` and `boot-ram-installer`) use direct `ssh -T`
    against the inventory IP instead of `clan ssh`. Revisit once upstream
    propagates remote exit codes and supports non-TTY execution (no upstream
    issue filed yet; closest is
    [clan-core#6094](https://git.clan.lol/clan/clan-core/issues/6094)).

- [ ] **Remaining cluster rollout & stack simplification**
  - Onboard the remaining 10–12 hosts directly onto LUKS.
  - Optionally migrate from the shared HA Tang VIP to a Clevis SSS threshold pin
    across independent Tang servers (see [LUKS full-disk encryption](luks.md)).
  - Legacy TPM PKI, OpenBao, and ACME/Lego (and `gocryptfs`) components were
    removed in PR #716; anything still needed later can be restored from that
    PR's git history. Adopt Clan's built-in PKI support once needed.
