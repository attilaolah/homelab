# TODO

Related: [Secret rotation](security/secret_rotation.md), [LUKS overview](storage/luks_overview.md), [PKI overview](pki/overview.md), [Index](index.md).

## Future upgrades

- [ ] **Post-quantum hybrid SSH CA and host keys (`mldsa44-ed25519`)**
  - OpenSSH 10.6p2 supports `mldsa44-ed25519` CA keys, host keys, and certificates (and already uses `mlkem768x25519-sha256` key exchange by default), but `clan-core`'s `sshd` service currently hardcodes `ed25519` for `openssh-ca`, `openssh`, and `openssh-cert` and has no open issue or PR yet on `git.clan.lol/clan/clan-core`.
  - Upgrade both `openssh-ca` (currently `ssh-ed25519`) and per-host keys/certs once upstream supports it (or open an upstream feature request/PR).

- [ ] **Upstream `clan ssh` exit-status and TTY quirks**
  - In `clan-core` (`pkgs/clan-cli/clan_lib/ssh/remote.py`), `Remote.interactive_ssh()` runs `subprocess.run(..., check=False)` and only checks `returncode` when password authentication (`sshpass`) is used—key-based `clan ssh -c ...` invocations silently exit `0` even when the remote command fails.
    It also always allocates a TTY (`ssh -t`), which is unsuitable for clean binary/text stdin piping.
  - Because of this, non-interactive helpers that rely on exit codes or piped stdin (such as `clevis-bind` and `boot-ram-installer`) use direct `ssh -T` against the inventory IP instead of `clan ssh` (see [Rollout conventions](operations/rollout_conventions.md)).
    Revisit once upstream propagates remote exit codes and supports non-TTY execution (no upstream issue filed yet; closest is [clan-core#6094](https://git.clan.lol/clan/clan-core/issues/6094)).

- [ ] **Remaining cluster rollout & stack simplification**
  - Onboard the remaining 10–12 hosts directly onto LUKS (see [Hostnames](operations/hostnames.md)).
  - Optionally migrate from the shared HA Tang VIP to a Clevis SSS threshold pin across independent Tang servers (see [LUKS overview](storage/luks_overview.md)).
  - Legacy OpenBao and `gocryptfs` components were removed in PR #716; anything still needed later can be restored from that PR's git history.
    The TPM 1.2 intermediate CA + Step CA ACME + Lego PKI stack was revived without `gocryptfs` (see [PKI overview](pki/overview.md)).
