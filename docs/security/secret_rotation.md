# Post-LUKS secret rotation

Related: [SOPS and operator keys](sops_and_keys.md), [Caddy HTTPS](../services/caddy.md), [Tailscale](../services/tailscale.md), [LUKS initrd unlock](../storage/luks_initrd_unlock.md), [Tang](../storage/tang.md), [TODO](../todo.md), [Index](../index.md).

## Why rotate

The initial 10 hosts (`acer`, `aloe`, `aria`, `hoya`, `ilex`, `inga`, `iris`, `rosa`, `sida`, `unio`) previously stored their SOPS machine age private key (`/var/lib/sops-nix/key.txt`) in cleartext on unencrypted disks that were repartitioned without shredding.
Runtime secrets themselves (`openssh`, `user-password-root`, `tailscale`, etc.) are decrypted into RAM (`/run/secrets`), not written to disk—however, because the encrypted SOPS ciphertexts are stored in git and `/nix/store`, recovering an old `/var/lib/sops-nix/key.txt` from unshredded blocks would allow decrypting any secret ever encrypted to that machine's age key.

Rotate the **machine age keys first**, then rotate every secret that was encrypted to them (`luks/passphrase`, `openssh-ca`, and `tpm-owner-auth` use `deploy = false` and were never encrypted to any machine key, so they do not need rotation).

## Checklist

- [x] **1. Machine SOPS age keys (`sops/machines/<host>/key.json`)**
  - Completed in PR #722 (see [SOPS and operator keys](sops_and_keys.md)): rotated the operator age key and all 10 machine SOPS age keys to post-quantum hybrid (`age1pq1…`) keys, deployed the new machine keys onto the LUKS-encrypted disks, rotated all secrets onto the new `ky1024_cv448` GPG encryption subkey (with fresh DEKs), and added a `no-classical-age-keys` `prek` hook.
  - Note: upstream Clan tracking for post-quantum hybrid age keys ([clan-core#7338](https://git.clan.lol/clan/clan-core/pulls/7338), [clan-core#8483](https://git.clan.lol/clan/clan-core/issues/8483)) only affects Clan's native `age` backend; the `sops` backend already supports `age1pq1…` keys cleanly.

- [x] **2. Root passwords (`user-password-root`)**
  - Regenerated for all 10 migrated hosts with `clan vars generate <host> --generator user-password-root --regenerate` and deployed sequentially with `clan machines update <host> --build-host localhost`.

- [x] **3. SSH host keys (`openssh` and `openssh-cert`)**
  - Regenerated host keys (and automatically re-signed `openssh-cert` using `openssh-ca`, which has `deploy = false` and was never encrypted to any machine key) for all 10 migrated hosts with `clan vars generate <host> --generator openssh --regenerate`, deployed sequentially, and refreshed `~/.ssh/known_hosts`.

- [x] **4. Shared Tailscale auth key (`tailscale/auth-key`)**
  - Replaced the pre-LUKS reusable Tailscale auth key with `clan vars generate iris --generator tailscale --regenerate`, revoked the old key in the Tailscale Admin Console, and deployed sequentially to all 10 hosts (see [Tailscale](../services/tailscale.md)).
    Existing post-LUKS node keys on encrypted disks remain valid without re-auth.

- [x] **5. Cloudflare API token (`caddy-cloudflare`)**
  - Replaced the `dorn.haus` Cloudflare API token with `clan vars generate aria ilex --generator caddy-cloudflare --regenerate`, deployed sequentially to `aria` and `ilex`, restarted `caddy.service` on both peers, and revoked the previous token (see [Caddy HTTPS](../services/caddy.md)).

- [x] **6. Initrd SSH host keys (`initrd-ssh`)**
  - Regenerated all 10 `initrd-ssh/ssh_host_mldsa44_ed25519_key` keypairs with `clan vars generate <host> --generator initrd-ssh --regenerate` and deployed sequentially (`task unlock` automatically pins the regenerated `.pub` files, see [LUKS initrd unlock](../storage/luks_initrd_unlock.md)).

- [x] **7. HA Tang keys and Clevis bindings (`tang-keys`, `tang/{key.sealed,keys.jwe}`, and LUKS Clevis slots)**
  - Rotated shared `tang-keys`, cleared and re-sealed `tang/{key.sealed,keys.jwe}` to the TPM 1.2 on `hoya`, `inga`, `iris`, and `acer` via `tang-seal`, deployed sequentially and flushed `/run/tang` (`tang-wipe.service`), and unbound/re-bound Clevis LUKS slots across all 10 hosts (`clevis luks unbind` then `clevis-bind`, canary reboot verified on `acer`).
    See [Tang](../storage/tang.md) and [Clevis + Tang enrolment](../storage/clevis_tang_enrolment.md).
