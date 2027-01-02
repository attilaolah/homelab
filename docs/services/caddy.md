# Caddy HTTPS

Related: [Homepage](homepage.md), [Pocket ID](pocket_id.md), [PKI overview](../pki/overview.md), [Secret rotation](../security/secret_rotation.md), [Index](../index.md).

`aria` and `ilex` serve `dorn.haus` and `auth.dorn.haus` through a shared virtual IP (`192.168.1.43`).
The HTTPS sites use Let's Encrypt production certificates.
Caddy uses only Cloudflare DNS-01 for issuance and renewal; HTTP-01 and TLS-ALPN-01 are disabled.
HTTP requests redirect to HTTPS.

`auth.dorn.haus` reverse-proxies over TLS 1.3 mTLS to Pocket ID on `aloe` (see [Pocket ID](pocket_id.md)), authenticating with the host's short-lived internal PKI certificate (`/run/pki/tls/tls.{crt,key}`) and pinning the cluster root CA (`tls-ca`).
`dorn.haus` reverse-proxies over the same mTLS arrangement to [Homepage](homepage.md) on `rosa`.
Caddy binds its admin API to a local-only Unix socket (`/run/caddy/admin.sock`, no TCP listener) so 2-day internal certificate renewals trigger a zero-downtime `caddy reload --force` without flapping keepalived.

Issuance needs outbound access to Cloudflare, Let's Encrypt and the configured DNS resolvers, and requires the `_acme-challenge.dorn.haus` and `_acme-challenge.auth.dorn.haus` TXT records to propagate publicly.
Public port forwarding is not needed for DNS-01, although clients still need appropriate DNS and routing to reach the private VIP; TCP 80 and 443 are needed for HTTP and HTTPS access, and UDP 443 is for HTTP/3.

Each host uses NixOS's default Caddy persistent storage at `/var/lib/caddy` for its own ACME account, certificates and private keys, protected at rest by the host's LUKS2 full-disk encryption (see [LUKS overview](../storage/luks_overview.md)).

## Cloudflare credential provisioning

Create a Cloudflare API token scoped to the `dorn.haus` zone with **Zone / Zone / Read** and **Zone / DNS / Edit** permissions.
From a local interactive terminal in this repository, generate the shared Clan variable for the Caddy hosts:

```sh
clan vars generate aria ilex --generator caddy-cloudflare --regenerate
```

`--regenerate` requests a new value for the persistent prompt, including if a value already exists.
Enter the token at the hidden prompt, not in a command argument, shell history, or a Nix file.
The shared `caddy-cloudflare/cloudflare` variable is encrypted in Clan's SOPS vars store and deployed only to `aria` and `ilex`.
The generating operator's configured Clan admin key is also an encryption recipient; both hosts have no default recipient groups.
Check the generated recipient metadata and commit it with the encrypted vars, never plaintext.
Clan deploys the secret as a root-owned, mode `0400` file; systemd copies it into Caddy's private credential directory at service start.
Only the credential directory path, not the token, is placed in Caddy's environment or the Nix store.
Caddy cannot start if its credential is absent.

After generating the token, deploy both peers:

```sh
clan machines update aria ilex
```

To rotate, create a replacement token with the same limited scope, rerun the `clan vars generate` command above with `--regenerate`, commit the encrypted changes, and deploy both hosts as above.
A secret change alone does not trigger an automatic Caddy restart or reload.
On each host, manually restart Caddy with `sudo systemctl restart caddy.service` so systemd loads the new credential.
An unrelated NixOS service configuration change may itself trigger a normal service restart.
Restart the standby first and check its health before restarting the active peer to reduce disruption.
Confirm both hosts are healthy and can renew before revoking the old token.

Each peer can obtain certificates independently via DNS-01 without owning the VIP.
Concurrent issuances may create multiple challenge TXT records; allow time for DNS propagation and check both Caddy journals if issuance fails.
Concurrent issuance and renewal have not been verified against Cloudflare and Let's Encrypt in this setup.
VRRP checks whether Caddy's service is active, not HTTPS readiness: initial issuance or failover to a peer without a valid certificate can still cause HTTPS downtime.
The higher-priority `ilex` can preempt the standby after recovery.
Plan for these limitations and Let's Encrypt rate limits when testing failover.
Nonlocal bind permits Caddy to start before keepalived assigns the VIP.
