# Post-LUKS secret rotation

Related: [SOPS and operator keys](sops_and_keys.md), [Caddy HTTPS](../services/caddy.md), [Tailscale](../services/tailscale.md), [LUKS initrd unlock](../storage/luks_initrd_unlock.md), [Tang](../storage/tang.md), [Index](../index.md).

## Why rotate

The initial 10 hosts (`acer`, `aloe`, `aria`, `hoya`, `ilex`, `inga`, `iris`, `rosa`, `sida`, `unio`) previously stored their SOPS machine age private key (`/var/lib/sops-nix/key.txt`) in cleartext on unencrypted disks that were repartitioned without shredding.
Runtime secrets themselves (`openssh`, `user-password-root`, `tailscale`, etc.) are decrypted into RAM (`/run/secrets`), not written to disk—however, because the encrypted SOPS ciphertexts are stored in git and `/nix/store`, recovering an old `/var/lib/sops-nix/key.txt` from unshredded blocks would allow decrypting any secret ever encrypted to that machine's age key.

The machine age keys were rotated first, followed by every secret encrypted to them.
The `luks/passphrase`, `openssh-ca`, and `tpm-owner-auth` secrets use `deploy = false` and were never encrypted to a machine key, so they did not need rotation.

## Rotation history

PR #722 rotated the operator age key and all 10 machine SOPS age keys to post-quantum hybrid keys, rotated secrets onto a new GPG encryption subkey with fresh data encryption keys, and added a guard against classical age keys (see [SOPS and operator keys](sops_and_keys.md)).
Upstream Clan tracking for post-quantum hybrid age keys ([clan-core#7338](https://git.clan.lol/clan/clan-core/pulls/7338), [clan-core#8483](https://git.clan.lol/clan/clan-core/issues/8483)) affects Clan's native `age` backend; the `sops` backend supports `age1pq1…` keys.

The root passwords and SSH host keys were regenerated for all 10 hosts and deployed sequentially.
Regenerating the `openssh` generator automatically re-signs `openssh-cert` using `openssh-ca`; the operator also refreshed `~/.ssh/known_hosts`.
The shared Tailscale auth key and the `dorn.haus` Cloudflare API token were replaced and the old credentials revoked (see [Tailscale](../services/tailscale.md) and [Caddy HTTPS](../services/caddy.md)).
Existing Tailscale node keys on encrypted disks remained valid without re-authentication.

The initrd SSH host keys were regenerated and deployed sequentially; `task unlock` pins their public keys (see [LUKS initrd unlock](../storage/luks_initrd_unlock.md)).
The shared Tang keys were rotated, re-sealed to the TPMs on `hoya`, `inga`, `iris`, and `acer`, and deployed with `/run/tang` flushed via `tang-wipe.service`.
Clevis slots were unbound and re-bound across the 10 hosts, with a canary reboot on `acer` (see [Tang](../storage/tang.md) and [Clevis + Tang enrolment](../storage/clevis_tang_enrolment.md)).
This is a historical account, not a safe procedure for a future Tang URL or key migration; plan and verify an independent unlock path before changing existing bindings.
