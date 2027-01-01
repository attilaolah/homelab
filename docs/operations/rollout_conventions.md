# Rollout conventions

Related: [Tasks](tasks.md), [ACME servers](../pki/acme_servers.md), [ACME clients](../pki/acme_clients.md), [PostgreSQL operations](../services/postgres_operations.md), [Index](../index.md).

Conventions that apply to every deployment and bootstrap procedure in this repository.

## Shell and environment

- Run every command from inside the `direnv` development shell; documentation shows bare commands (`clan machines update …`) and never wraps them in `direnv` or `nix develop`.
- After modifying `.envrc` or `flake.nix`, run `direnv reload`.
- Prefer `rom` over `nix` in interactive sessions; use `nix` in documentation.

## Deploying

- Deploy with `clan machines update <host> --build-host localhost`, or use [Tasks](tasks.md) to roll through all hosts sequentially.
- Deploy clustered services one node at a time where quorum matters (for example etcd, Keepalived peers, Caddy peers).
- Tools that write Clan vars to the local repository (`tpm-tls-sign`, `acme-provision`, `tang-seal`, `clevis-bind`) must be run sequentially, never in parallel.
  If one is interrupted, rerun it before deploying.

## Bootstrap tags

Some services use a two-step tag flow in `inventory/data.nix` so Clan does not create empty placeholder secrets:

1. Add the host to the `*_bootstrap` tag (`acme_bootstrap`, `acme_client_bootstrap`) and deploy.
2. Move the host to the final tag (`acme`, `acme_client`) locally, without deploying yet.
3. Run the provisioning tool locally (`tpm-tls-sign`, `acme-provision`), commit the generated vars, and deploy.

See [ACME servers](../pki/acme_servers.md) and [ACME clients](../pki/acme_clients.md).

## `clan ssh` quirks

- `clan ssh <host> -c …` passes trailing arguments as `argv` to `exec` (not a shell string), always allocates a TTY, and swallows non-zero exit codes on key-based auth.
- Wrap shell expressions in `clan ssh <host> -c bash -c '…'`, or use direct `ssh -T` against the inventory IP when exit codes or piped stdin matter.
- Non-interactive helpers such as `clevis-bind` and `boot-ram-installer` use direct `ssh -T` for these reasons.

## Git

- Commits are GPG-signed; never disable signing.
- Push over SSH only.
