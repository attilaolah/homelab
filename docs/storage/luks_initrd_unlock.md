# LUKS initrd networking and SSH unlock

Related: [LUKS overview](luks_overview.md), [Enrolling a host](luks_enrolling_host.md), [Clevis + Tang enrolment](clevis_tang_enrolment.md), [Tasks](../operations/tasks.md), [Index](../index.md).

## Initrd networking and SSH

`modules/tags/luks.nix` configures systemd stage-1 networking and SSH:

- `boot.initrd.network.flushBeforeStage2 = true` so stage-2 `systemd-networkd` starts cleanly (including IPv6 and mDNS).
- `boot.initrd.systemd.network`:
  - `enable = true`
  - `wait-online.anyInterface = true` (needed later when Clevis waits on `network-online.target`, and safe on multi-NIC hosts)
  - A network unit matching wired Ethernet (`matchConfig = { Type = "ether"; Kind = "!*"; };`) with `networkConfig.DHCP = "ipv4"`.
    Matching by type instead of interface name avoids breakage if a USB NIC is moved to another port.
- `boot.initrd.network.ssh`:
  - `enable = true`, `port = 2222`
  - `hostKeys` pointing to the machine's `initrd-ssh` activation secret
  - `authorizedKeys` inherited from `users.users.root.openssh.authorizedKeys` (already populated by `inventory/instances/sshd.nix`)
  - `extraConfig`:

    ```text
    DisableForwarding yes
    ```

    (`ForceCommand` is intentionally omitted so an operator can still open a stage-1 shell over port `2222` to inspect `journalctl` or block devices if boot stalls before the passphrase prompt.)
- Per-machine NIC kernel modules live in each machine's `configuration.nix` via `boot.initrd.availableKernelModules` to keep initrds minimal.

## Local unlock helper (`task unlock`)

Exposed via `Taskfile.yaml` (`task unlock -- <machine>`), backed by the `overlays/unlock_host/` Nix package (`UNLOCK_HOST` in `devShells.default`):

1. Resolves `<machine>` to its LAN IPv4 address from `inventory/data.nix`.
2. Loads the machine's initrd SSH public host key from `vars/per-machine/<machine>/initrd-ssh/ssh_host_mldsa44_ed25519_key.pub/value` into a temporary `known_hosts` file with strict host-key checking.
3. Decrypts `luks/passphrase` locally with `clan vars get <machine> luks/passphrase` in memory (never written to disk or passed as a CLI argument).
4. Opens a PTY to `ssh -tt -p 2222 root@<ip> 'exec /bin/systemd-tty-ask-password-agent --watch'`, waits for the `systemd-tty-ask-password-agent` prompt, sends the passphrase, and waits for the initrd SSH session to close as stage-1 switches root.

## Manual fallback

If `task unlock` is unavailable, first verify the initrd host key through a trusted channel and ensure it is in `~/.ssh/known_hosts` (see [Troubleshooting](#troubleshooting)).
Then run from the repository's `direnv` shell:

```sh
clan vars get <machine> luks/passphrase
ssh -tt -p 2222 -o StrictHostKeyChecking=yes -o UserKnownHostsFile=~/.ssh/known_hosts -o GlobalKnownHostsFile=/dev/null root@<machine-ip> /bin/systemd-tty-ask-password-agent --watch
```

## Troubleshooting

- **Host never reaches port `2222`:** check that the NIC driver is listed in the machine's `boot.initrd.availableKernelModules` (see [Enrolling a host](luks_enrolling_host.md)).
- **Host-key mismatch:** verify the host and its presented key through a trusted channel, such as its physical console.
  Never provide the LUKS passphrase to an unverified host.
  Unlock at the console, or compare the fingerprint of the repository's public key with the independently verified initrd host-key fingerprint:

  ```sh
  ssh-keygen -lf 'vars/per-machine/<machine>/initrd-ssh/ssh_host_mldsa44_ed25519_key.pub/value'
  ```

  Only if the fingerprints match, replace any stale port-2222 entry in `~/.ssh/known_hosts` with that verified key before using the manual fallback:

  ```sh
  ssh-keygen -R '[<machine-ip>]:2222' -f ~/.ssh/known_hosts
  printf '[%s]:2222 %s\n' '<machine-ip>' "$(cat 'vars/per-machine/<machine>/initrd-ssh/ssh_host_mldsa44_ed25519_key.pub/value')" >> ~/.ssh/known_hosts
  ```

  Alternatively, restore the correct pinned key in `vars/per-machine/<machine>/initrd-ssh/` and rerun `task unlock`.
  Once the host is unlocked, regenerate and redeploy the key if replacement is still needed (see [Secret rotation](../security/secret_rotation.md)).
