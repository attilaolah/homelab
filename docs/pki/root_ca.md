# Root CA

Related: [PKI overview](overview.md), [ACME servers](acme_servers.md), [Index](../index.md).

## Procedure

Generate the shared `tls-ca` keypair once:

```sh
clan vars generate acer --generator tls-ca
```

## Verification

Verify `vars/shared/tls-ca/ca.key` has **no** `machines/` recipients (`deploy = false`), then commit the generated vars and deploy all machines so they trust `ca.crt`.

Next: [ACME servers](acme_servers.md).
