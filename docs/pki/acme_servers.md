# ACME servers (`acer` and `inga`)

Related: [PKI overview](overview.md), [Root CA](root_ca.md), [ACME clients](acme_clients.md), [Intermediate rotation](intermediate_rotation.md), [Index](../index.md).

Both `acer` and `inga` already have `machine.tpm = "1.2"` (`tcsd`, `tpm-tools`, and TPM ownership from the [Tang](../storage/tang.md) setup).

## Onboarding procedure

1. Start with both hosts in `acme_bootstrap` in `inventory/data.nix` (and `acme = []`), then deploy them:

   ```sh
   clan machines update acer inga --build-host localhost
   ```

2. Generate the TPM-bound RSA-2048 key and CSR in `/run/pki/tpm/` on each host:

   ```sh
   for host in acer inga; do
     clan ssh "$host" -c tpm-tls-bootstrap
   done
   ```

   Because `/run/pki/tpm` is on `tmpfs`, do not reboot between `tpm-tls-bootstrap` and `tpm-tls-sign` (if a host reboots, simply rerun `tpm-tls-bootstrap`).

3. Move `acer` and `inga` from `acme_bootstrap` to `acme` in `inventory/data.nix` locally (do **not** deploy yet), so Clan knows about their `tpm/ca.{key,crt}` vars, then sign and store both intermediates locally:

   ```sh
   for host in acer inga; do
     tpm-tls-sign "$host"
   done
   ```

   Run `tpm-tls-sign` sequentially (never in parallel), as each invocation updates two Clan vars (`tpm/ca.key` and `tpm/ca.crt`) in the local repository; if interrupted mid-run, simply rerun it before deploying.

   Commit the generated `vars/per-machine/{acer,inga}/tpm/` files, reload the dev shell so `acme-provision` picks up the updated `acme` host list (`.envrc` watches `inventory/data.nix`), and deploy:

   ```sh
   direnv reload
   clan machines update acer inga --build-host localhost
   ```

4. Verify socket activation on both ACME servers from an authorized cluster host (port `9000` is firewalled to cluster ACME nodes and clients):

   ```sh
   clan ssh acer -c curl -fsS https://acer.node.dorn.haus:9000/acme/internal/directory
   clan ssh acer -c curl -fsS https://inga.node.dorn.haus:9000/acme/internal/directory
   ```

## Next step

Provision the ACME clients: [ACME clients](acme_clients.md).
