# Garage S3 storage

Related: [PKI overview](../pki/overview.md), [LUKS overview](../storage/luks_overview.md), [rollout conventions](../operations/rollout_conventions.md).

Garage runs as a single node on sida (`192.168.1.121`), without Caddy or a separate service hostname.
Its S3 endpoint is `https://sida.node.dorn.haus:3900`, bound to sida's existing LAN address.
Resolve that node name to `192.168.1.121` and use the name in the URL so the node certificate's DNS SAN is verified.
The endpoint uses path-style bucket URLs and region `garage`.
Stunnel forwards the original TCP stream without changing the HTTP Host, path or S3 signature.

Only the `192.168.1.0/24` LAN may reach the listener, and TLS 1.3 requires a client certificate signed by the cluster CA.
Any valid cluster-CA client certificate is accepted; there is no per-client certificate allowlist or revocation here.
Clients also need an S3 access key with the appropriate bucket permissions.
Clients must trust the cluster CA, verify the node hostname and supply their own client certificate and private key; applications without client certificate support need a separately configured local TLS client proxy.
The underlying S3 API, RPC and admin API bind to loopback only, so local users can reach them directly; restrict shell access to sida.
Garage's replication factor is one, which upstream recommends only for test deployments: disk or host failure can lose data and there is no zone resilience, so keep and test independent backups.
Metadata and objects use `/var/lib/garage` on sida's LUKS-encrypted root filesystem; monitor available disk space.

## Procedure

Before deploying, ensure the new module files are tracked by Git so the flake includes them, then generate and deploy Clan vars through the normal rollout process.
The per-node RPC secret and admin token are encrypted Clan secrets, not Nix store values; before generation, local evaluation can show `/no-such-path` as a placeholder.
Do not regenerate them casually: preserve the RPC secret and protect the full-access admin token.
Systemd loads the secrets into private credentials and the service copies them into its private runtime directory with mode `0600` before starting Garage.
Garage's permission check remains enabled, and the root CLI reads the original Clan secret paths from its configuration rather than the service's runtime copies.
After the service has started, initialize a **new** empty cluster once on sida as root, provided `garage layout show` reports version 0 with no staged changes:

```sh
garage status
garage layout assign -z basement -c 1G <node-id>
garage layout show
garage layout apply --version 1
```

Replace `<node-id>` with the ID shown by `garage status`.
The `basement` zone identifies the location rather than grouping future sites under a generic `home` zone.
Review the staged changes before applying them; applying a layout applies all staged changes.
The capacity is ignored for this single-node layout, not a disk quota; it can be changed if nodes are added later.
Do not reapply these initial layout commands on an existing cluster; inspect `garage layout show` and follow Garage's layout documentation for later changes.
Create a bucket and an application-specific key, and grant only the required permissions:

```sh
garage bucket create my-bucket
garage key create my-app
garage bucket allow my-bucket --read --write --key my-app
```

Save the displayed access key and secret securely and configure the application for path-style S3, the endpoint and region above, CA validation, and client certificate authentication.

The pinned Garage package is 2.6.0 with the `webadmin` build feature, providing the built-in admin UI on `127.0.0.1:3903`.
From a trusted workstation, open a dedicated SSH tunnel and visit `http://127.0.0.1:3903` locally:

```sh
ssh -N -L 3903:127.0.0.1:3903 root@192.168.1.121
```

The browser-to-local-tunnel leg is plaintext loopback, while SSH encrypts the network hop; do not expose or share the local tunnel.
Log in using the Clan-managed `garage/admin-token` secret, obtained securely by an authorized administrator; do not paste it into commands or logs.

## Verification

On sida, check `systemctl status garage garage-tls` and `garage status`.
From an authorized LAN client, verify an S3 request with its client certificate and valid S3 credentials; also check that connections without a client certificate are rejected.
Verify that the admin port is not reachable from the LAN and that sources outside the LAN cannot reach port 3900.
Certificate issuance triggers a stunnel reload, so renewed certificates are used without changing S3 endpoints.

## Troubleshooting

If Garage is not yet assigned a role, perform the one-time layout procedure above.
If TLS fails, check the client certificate chain, cluster CA trust, node DNS name, certificate expiry and `journalctl -u garage-tls -u issue-tls-certificate`.
The local admin interface is deliberately not HTTPS on its own and must not be exposed directly to the network.
