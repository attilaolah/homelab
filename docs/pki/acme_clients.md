# ACME clients (all nodes)

Related: [PKI overview](overview.md), [ACME servers](acme_servers.md), [Rollout conventions](../operations/rollout_conventions.md), [Index](../index.md).

Every node, including `acer` and `inga`, runs Lego against both ACME servers.
EAB credentials are one-time bootstrap material; durable ACME account state is stored per machine as Clan SOPS secrets:

```text
acme-accounts/acer-account.{json,key}
acme-accounts/inga-account.{json,key}
```

Do not add a machine directly to `acme_client` before provisioning both accounts, or Clan will populate empty placeholder account files.

## Procedure

1. Add the target machine(s) to `acme_client_bootstrap` in `inventory/data.nix` and deploy both ACME servers alongside the target machine(s) so the ACME server firewall opens port `9000` for the new client IPs:

   ```sh
   clan machines update acer inga <machine> --build-host localhost
   ```

2. Move the machine(s) from `acme_client_bootstrap` to `acme_client` in `inventory/data.nix` locally (do **not** deploy yet), then provision both ACME endpoints from this repo:

   ```sh
   for acme_host in acer inga; do
     acme-provision "$acme_host" <machine>
   done
   ```

   Run `acme-provision` sequentially (never in parallel), as it stops `step-ca-proxy.socket` briefly while updating BadgerDB and writes two Clan vars (`account.json` and `account.key`) to the local repository; if interrupted mid-run, simply rerun it before deploying.

3. Commit the generated `vars/per-machine/<machine>/acme-accounts/` files and deploy:

   ```sh
   clan machines update <machine> --build-host localhost
   ```

4. Verify the issued ECDSA P-384 leaf certificate has only the expected DNS SANs and no IP SAN (`subject=` is empty):

   ```sh
   clan ssh <machine> -c bash -c 'openssl x509 -in /run/pki/tls/tls.crt -noout -subject -issuer -dates -ext subjectAltName'
   ```

   TLS-ALPN-01 still listens on the machine's LAN IP at port `443`; that address is not requested as a certificate identifier.
