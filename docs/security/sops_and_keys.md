# SOPS and operator keys

Related: [Secret rotation](secret_rotation.md), [Rollout conventions](../operations/rollout_conventions.md), [Index](../index.md).

## SOPS

Clan manages machine secrets with SOPS.

This Clan cluster was created with a classical age key, and the first 10 machines were added with classical machine keys.

In [#722] (2026-12-22), I rotated the operator age key and all 10 machine SOPS age keys to post-quantum hybrid (`age1pq1…`, ML-KEM-768 + X25519) keys, and deployed the new machine keys onto the LUKS-encrypted disks.
The operator age key no longer lives at the repo root; it is stored at `~/.config/sops/age/keys.txt` (SOPS and Clan's default location), alongside my primary GPG key `07E6C0643FD142C3` as an additional operator recipient.

I also added a second GPG `[E]` encryption subkey, type `ky1024_cv448`, next to my existing `rsa4096` subkey (which expires on 2027-03-26 anyway), and ran `sops rotate` across all secrets so they are encrypted to the new hybrid subkey now (with fresh data encryption keys).
Because Clan's bundled GnuPG 2.4 cannot encrypt or decrypt `ky1024_cv448` subkeys, `devShells.default` in `flake.nix` provides `pkgs.gnupg_25_experimental` (GnuPG 2.5) and exports `SOPS_GPG_EXEC` to point to it.

A `prek` hook (`no-classical-age-keys` in `prek.toml`) guards against accidentally committing classical `age1…` public keys back into the repository.

[#722]: https://github.com/attilaolah/homelab/pull/722
