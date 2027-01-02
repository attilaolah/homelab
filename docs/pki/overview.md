# PKI overview

Related: [Root CA](root_ca.md), [ACME servers](acme_servers.md), [ACME clients](acme_clients.md), [Intermediate rotation](intermediate_rotation.md), [Caddy HTTPS](../services/caddy.md), [Pocket ID](../services/pocket_id.md), [PostgreSQL HA](../services/postgres.md), [Index](../index.md).

Internal TLS uses a three-layer chain with no static certificate material under `/etc` and no unencrypted private CA keys on disk.

## Architecture

- **Cold Root CA (`tls-ca/ca.{crt,key}`):** Shared Clan var (`ML-DSA-65`, valid 10 years, `CA:true, pathlen:1`).
  `ca.key` is encrypted only to operator SOPS keys (`deploy = false`) and never leaves the operator workstation.
  `ca.crt` is public and added to `security.pki.certificateFiles` on every machine once generated (see [Root CA](root_ca.md)).
- **Two TPM 1.2 Intermediate CAs (`acer` and `inga`):** Each ACME server holds an `RSA-2048` intermediate key generated inside its TPM 1.2 (`simple-tpm-pk11`), stored as an SRK-wrapped Clan SOPS secret (`tpm/ca.key`, `deploy = true`), and signed by the cold root for **1 year** (`365d`) with:
  - `basicConstraints = critical, CA:true, pathlen:0`
  - `keyUsage = critical, keyCertSign, cRLSign`
  - `extendedKeyUsage = serverAuth, clientAuth`
  - `nameConstraints = critical, permitted;DNS:.node.dorn.haus, permitted;DNS:.svc, permitted;IP:192.168.1.0/255.255.255.0, excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0`
- **Socket-activated Step CA (`step-ca-proxy.socket` on `:9000`):** Runs on `acer` and `inga`, serving ACMEv2 with mandatory EAB at `https://<host>.node.dorn.haus:9000/acme/internal/directory`.
  The BadgerDB database lives directly at `/var/lib/step-ca/db` on the LUKS2-encrypted root filesystem (no `gocryptfs` layer).
  `systemd-socket-proxyd` stops `step-ca` after 2 minutes of inactivity (see [ACME servers](acme_servers.md)).
- **Uniform short-lived host leaves (all 10 nodes, including `acer` and `inga`):** Every machine runs Lego (`issue-tls-certificate.{service,timer}`) using TLS-ALPN-01 on `${LAN_IP}:443` (avoiding Caddy's `192.168.1.43:443` VIP) and fails over across both ACME servers.
  Leaves use **ECDSA P-384 (`ec384`)**, are valid for **8 days (`192h`)**, and refresh every **2 days** with 1 hour of jitter.
  Leaves contain DNS SANs only (empty `Subject`, `critical` `subjectAltName`), because `step-ca` runs with `forceCN = false` and the client no longer requests an IP SAN.
  The LAN IP remains the TLS-ALPN-01 listener address, not a certificate identifier.
  The TPM intermediates are never used directly as host/client certificates (see [ACME clients](acme_clients.md)).

## Runtime paths

Canonical runtime paths (defined in [modules/lib/pki.nix](../../modules/lib/pki.nix)):

```text
/run/pki/tls/tls.crt      # Leaf + intermediate fullchain (0644 root:tls)
/run/pki/tls/tls.key      # Ephemeral ECDSA P-384 private key (0640 root:tls)
/run/pki/acme/            # Ephemeral Lego working directory (0700 root:root)
/run/pki/tpm/ca.{crt,key} # Symlinks on ACME hosts only (0700 root:root)
/var/lib/step-ca/db       # Persistent ACME BadgerDB on ACME hosts (LUKS2-encrypted)
```

## Troubleshooting

- **`issue-tls-certificate.service` fails with "error while reading the certificate":** remove all files in `/run/pki/acme/certificates/` (both `.crt` and the leftover `.json`/`.issuer.crt` metadata), then start the service again.
- **Certificates still carry a `CN=` after a CA config change:** clear `/run/pki/acme/certificates/*`, rerun `issue-tls-certificate.service`, then restart long-running consumers (for example `patroni.service`, see [PostgreSQL HA](../services/postgres.md)).
