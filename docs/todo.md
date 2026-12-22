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
encrypted to them (`luks/passphrase` and `openssh-ca` use `deploy = false` and
were never encrypted to any machine key, so they do not need rotation):

- [x] **1. Machine SOPS age keys (`sops/machines/<host>/key.json`)**
  - Completed in PR #722 (see [Security](security.md)): rotated the operator
    backup age key and all 10 machine SOPS age keys to post-quantum hybrid
    (`age1pq1…`) keys, deployed the new machine keys onto the LUKS-encrypted
    disks, rotated all secrets onto the new `ky1024_cv448` GPG encryption subkey
    (with fresh DEKs), and added a `no-classical-age-keys` `prek` hook.
  - Note: upstream Clan tracking for post-quantum hybrid age keys
    ([clan-core#7338](https://git.clan.lol/clan/clan-core/pulls/7338),
    [clan-core#8483](https://git.clan.lol/clan/clan-core/issues/8483)) only
    affects Clan's native `age` backend; the `sops` backend already supports
    `age1pq1…` keys cleanly.

- [ ] **2. Root passwords (`user-password-root`)**
  - Regenerate for all 10 migrated hosts:
    ```sh
    clan vars generate --regenerate --generator user-password-root
    ```
  - Deploy with `clan m update --build-host localhost`.

- [ ] **3. SSH host keys (`openssh` and `openssh-cert`)**
  - Regenerate host keys (automatically re-signs `openssh-cert` using
    `openssh-ca`, which has `deploy = false` and was never encrypted to any
    machine key):
    ```sh
    clan vars generate --regenerate --generator openssh
    ```
  - Deploy with `clan m update --build-host localhost` and prune stale entries
    from `~/.ssh/known_hosts` if needed.

- [ ] **4. Shared Tailscale auth key (and any other secrets previously encrypted
      to these machines)**
  - Revoke or rotate the pre-LUKS reusable Tailscale auth key once all nodes are
    re-enrolled.

- [ ] **5. Cloudflare API token (`caddy-cloudflare`)**
  - Although rolled once during PR #716, the token is still encrypted to the
    pre-LUKS `aria` and `ilex` machine age keys. Rotate it once more (and revoke
    the previous token) after rotating the `aria` and `ilex` machine SOPS age
    keys in step 1 (see [Caddy HTTPS](caddy.md)).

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
