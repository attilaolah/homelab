# Homepage dashboard

Related: [Caddy HTTPS](caddy.md), [Pocket ID](pocket_id.md), [Index](../index.md).

`rosa` runs [Homepage](https://gethomepage.dev/) (tagged `homepage` in `inventory/data.nix`).
The Caddy peers serve it at `https://dorn.haus` using the existing virtual IP.
This is a single instance: a reboot or failure of `rosa` makes the dashboard unavailable.

Homepage listens only on `127.0.0.1:8082`.
Stunnel listens on `rosa`'s LAN address at port `18082` and forwards to Homepage.
Caddy connects over TLS 1.3 mTLS, verifies `rosa.node.dorn.haus` against the cluster CA, and presents its node certificate.
The firewall permits only the Caddy hosts to connect to the stunnel port, and stunnel verifies their certificate names.
Certificate issuance reloads stunnel and the Caddy peers reload their client certificates.

Homepage uses its built-in OIDC login with [Pocket ID](pocket_id.md).
Anyone authorized for the Pocket ID client can access the dashboard; restrict the client to appropriate user groups in Pocket ID.
The health check and static assets remain public.

## Procedure

1. In Pocket ID, create a confidential OIDC client named Dornhaus with callback URL `https://dorn.haus/api/auth/callback/homepage-oidc` and enable PKCE.
   Restrict the client to the intended user groups, and record its client ID and generated client secret securely.
2. Generate the independent session secret and import the client credentials at the hidden prompts:

   ```sh
   clan vars generate rosa --generator homepage-auth
   clan vars generate rosa --generator homepage-oidc
   ```

   Commit the encrypted variables, never the plaintext credentials.
   Do not regenerate the session secret casually: doing so invalidates existing sessions.

3. Ensure new module files are tracked by Git, then deploy `rosa` before the Caddy peers:

   ```sh
   task update -- rosa
   task update -- aria ilex
   ```

To rotate the client secret, create a new Pocket ID client secret, regenerate `homepage-oidc` with `--regenerate`, commit the encrypted vars, and redeploy `rosa`.
Restart `homepage-dashboard.service` on `rosa` so systemd loads the new credentials.
Verify a new login before revoking the old secret.

## Verification

Check `systemctl status homepage-dashboard homepage-tls` on `rosa`, then visit `https://dorn.haus`.
In a private browser session, verify that the dashboard requires login and that an authorized Pocket ID user can sign in.
To test the Caddy VIP directly from a machine that trusts the public certificate:

```sh
curl -fsS --resolve dorn.haus:443:192.168.1.43 https://dorn.haus/api/healthcheck
```

Verify the dashboard's loopback port is not reachable over the network and that the TLS port rejects connections from non-Caddy hosts and clients without an authorized certificate.

## Troubleshooting

Check `journalctl -u homepage-dashboard -u homepage-tls -u issue-tls-certificate` on `rosa` and `journalctl -u caddy` on the active Caddy peer.
Check node certificate issuance, the cluster CA and hostname if the upstream TLS connection fails.
