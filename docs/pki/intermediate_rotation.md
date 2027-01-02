# Annual intermediate CA rotation

Related: [PKI overview](overview.md), [ACME servers](acme_servers.md), [Root CA](root_ca.md), [Index](../index.md).

## Procedure

Intermediate CAs live for 1 year (`365d`).
Rotate one ACME server at a time while the other continues serving renewals:

1. Move the target ACME host from `acme` to `acme_bootstrap` in `inventory/data.nix` and deploy it so `tpm-tls-bootstrap` is installed and Step CA is stopped:

   ```sh
   clan machines update <host> --build-host localhost
   ```

2. Remove the old `/run/pki/tpm/ca.key` symlink (otherwise `tpm-tls-bootstrap` refuses to overwrite it) and generate a fresh TPM-bound RSA-2048 key and CSR:

   ```sh
   clan ssh <host> -c bash -c 'rm -f /run/pki/tpm/ca.key /run/pki/tpm/ca.csr && tpm-tls-bootstrap'
   ```

3. Move `<host>` back from `acme_bootstrap` to `acme` in `inventory/data.nix` locally (do **not** deploy yet), then sign and store the new 1-year intermediate:

   ```sh
   tpm-tls-sign <host>
   ```

4. Commit the updated `vars/per-machine/<host>/tpm/` files and deploy `<host>` to restore Step CA:

   ```sh
   clan machines update <host> --build-host localhost
   ```

## Verification

Verify the endpoint responds on `<host>.node.dorn.haus:9000`, then repeat the procedure for the second ACME host.
