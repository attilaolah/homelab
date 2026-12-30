# PKI

## Architecture

Internal TLS uses a three-layer chain with no static certificate material under `/etc` and no unencrypted private CA
keys on disk:

- **Cold Root CA (`tls-ca/ca.{crt,key}`):** Shared Clan var (`ML-DSA-65`, valid 10 years, `CA:true, pathlen:1`).
  `ca.key` is encrypted only to operator SOPS keys (`deploy = false`) and never leaves the operator workstation.
  `ca.crt` is public and added to `security.pki.certificateFiles` on every machine once generated.
- **Two TPM 1.2 Intermediate CAs (`acer` and `inga`):** Each ACME server holds an `RSA-2048` intermediate key generated
  inside its TPM 1.2 (`simple-tpm-pk11`), stored as an SRK-wrapped Clan SOPS secret (`tpm/ca.key`, `deploy = true`), and
  signed by the cold root for **1 year** (`365d`) with:
  - `basicConstraints = critical, CA:true, pathlen:0`
  - `keyUsage = critical, keyCertSign, cRLSign`
  - `extendedKeyUsage = serverAuth, clientAuth`
  - `nameConstraints = critical, permitted;DNS:.node.dorn.haus, permitted;IP:192.168.1.0/255.255.255.0, excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0`
- **Socket-activated Step CA (`step-ca-proxy.socket` on `:9000`):** Runs on `acer` and `inga`, serving ACMEv2 with
  mandatory EAB at `https://<host>.node.dorn.haus:9000/acme/internal/directory`. The BadgerDB database lives directly at
  `/var/lib/step-ca/db` on the LUKS2-encrypted root filesystem (no `gocryptfs` layer). `systemd-socket-proxyd` stops
  `step-ca` after 2 minutes of inactivity.
- **Uniform short-lived host leaves (all 10 nodes, including `acer` and `inga`):** Every machine runs Lego
  (`issue-tls-certificate.{service,timer}`) using TLS-ALPN-01 on `${LAN_IP}:443` (avoiding Caddy's `192.168.1.43:443`
  VIP) and fails over across both ACME servers. Leaves use **ECDSA P-384 (`ec384`)**, are valid for **8 days (`192h`)**,
  and refresh every **2 days** with 1 hour of jitter. The TPM intermediates are never used directly as host/client
  certificates.

Canonical runtime paths (defined in [modules/lib/pki.nix](../modules/lib/pki.nix)):

```text
/run/pki/tls/tls.crt      # Leaf + intermediate fullchain (0644 root:tls)
/run/pki/tls/tls.key      # Ephemeral ECDSA P-384 private key (0640 root:tls)
/run/pki/acme/            # Ephemeral Lego working directory (0700 root:root)
/run/pki/tpm/ca.{crt,key} # Symlinks on ACME hosts only (0700 root:root)
/var/lib/step-ca/db       # Persistent ACME BadgerDB on ACME hosts (LUKS2-encrypted)
```

## 1. Generate the Cold Root CA

Generate the shared `tls-ca` keypair once:

```sh
clan vars generate acer --generator tls-ca
```

Verify `vars/shared/tls-ca/ca.key` has **no** `machines/` recipients (`deploy = false`), then commit the generated vars
and deploy all machines so they trust `ca.crt`.

## 2. Onboard the TPM 1.2 ACME Servers (`acer` and `inga`)

Both `acer` and `inga` already have `machine.tpm = "1.2"` (`tcsd`, `tpm-tools`, and TPM ownership from Tang setup).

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

   Because `/run/pki/tpm` is on `tmpfs`, do not reboot between `tpm-tls-bootstrap` and `tpm-tls-sign` (if a host reboots,
   simply rerun `tpm-tls-bootstrap`).

3. Move `acer` and `inga` from `acme_bootstrap` to `acme` in `inventory/data.nix` locally (do **not** deploy yet), so
   Clan knows about their `tpm/ca.{key,crt}` vars, then sign and store both intermediates locally:

   ```sh
   for host in acer inga; do
     tpm-tls-sign "$host"
   done
   ```

   Run `tpm-tls-sign` sequentially (never in parallel), as each invocation updates two Clan vars (`tpm/ca.key` and
   `tpm/ca.crt`) in the local repository; if interrupted mid-run, simply rerun it before deploying.

   Commit the generated `vars/per-machine/{acer,inga}/tpm/` files, reload the dev shell so `acme-provision` picks up the
   updated `acme` host list (`.envrc` watches `inventory/data.nix`), and deploy:

   ```sh
   direnv reload
   clan machines update acer inga --build-host localhost
   ```

4. Verify socket activation on both ACME servers from an authorized cluster host (port `9000` is firewalled to cluster
   ACME nodes and clients):

   ```sh
   clan ssh acer -c curl -fsS https://acer.node.dorn.haus:9000/acme/internal/directory
   clan ssh acer -c curl -fsS https://inga.node.dorn.haus:9000/acme/internal/directory
   ```

## 3. Provision ACME Clients (All Nodes, Including `acer` and `inga`)

EAB credentials are one-time bootstrap material; durable ACME account state is stored per machine as Clan SOPS secrets:

```text
acme-accounts/acer-account.{json,key}
acme-accounts/inga-account.{json,key}
```

Do not add a machine directly to `acme_client` before provisioning both accounts, or Clan will populate empty
placeholder account files.

1. Add the target machine(s) to `acme_client_bootstrap` in `inventory/data.nix` and deploy both ACME servers alongside
   the target machine(s) so the ACME server firewall opens port `9000` for the new client IPs:

   ```sh
   clan machines update acer inga <machine> --build-host localhost
   ```

2. Move the machine(s) from `acme_client_bootstrap` to `acme_client` in `inventory/data.nix` locally (do **not** deploy
   yet), then provision both ACME endpoints from this repo:

   ```sh
   for acme_host in acer inga; do
     acme-provision "$acme_host" <machine>
   done
   ```

   Run `acme-provision` sequentially (never in parallel), as it stops `step-ca-proxy.socket` briefly while updating
   BadgerDB and writes two Clan vars (`account.json` and `account.key`) to the local repository; if interrupted mid-run,
   simply rerun it before deploying.

3. Commit the generated `vars/per-machine/<machine>/acme-accounts/` files and deploy:

   ```sh
   clan machines update <machine> --build-host localhost
   ```

4. Verify the issued ECDSA P-384 leaf certificate:

   ```sh
   clan ssh <machine> -c bash -c 'openssl x509 -in /run/pki/tls/tls.crt -noout -subject -issuer -dates -ext subjectAltName'
   ```

## Annual Intermediate CA Rotation

Intermediate CAs live for 1 year (`365d`). Rotate one ACME server at a time while the other continues serving renewals:

1. Move the target ACME host from `acme` to `acme_bootstrap` in `inventory/data.nix` and deploy it so `tpm-tls-bootstrap`
   is installed and Step CA is stopped:

   ```sh
   clan machines update <host> --build-host localhost
   ```

2. Remove the old `/run/pki/tpm/ca.key` symlink (otherwise `tpm-tls-bootstrap` refuses to overwrite it) and generate a
   fresh TPM-bound RSA-2048 key and CSR:

   ```sh
   clan ssh <host> -c bash -c 'rm -f /run/pki/tpm/ca.key /run/pki/tpm/ca.csr && tpm-tls-bootstrap'
   ```

3. Move `<host>` back from `acme_bootstrap` to `acme` in `inventory/data.nix` locally (do **not** deploy yet), then sign
   and store the new 1-year intermediate:

   ```sh
   tpm-tls-sign <host>
   ```

4. Commit the updated `vars/per-machine/<host>/tpm/` files and deploy `<host>` to restore Step CA:

   ```sh
   clan machines update <host> --build-host localhost
   ```

5. Verify the endpoint responds on `<host>.node.dorn.haus:9000`, then repeat steps 1–4 for the second ACME host.
