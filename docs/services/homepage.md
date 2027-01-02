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

**Homepage currently has no authentication.**
Anyone able to reach `dorn.haus`, including through public ingress, can view it and use any exposed functionality.
Keep configuration and dashboard content suitable for public access until OIDC is configured.

## Procedure

Ensure new module files are tracked by Git, then deploy `rosa` before the Caddy peers:

```sh
task update -- rosa
task update -- aria ilex
```

## Verification

Check `systemctl status homepage-dashboard homepage-tls` on `rosa`, then visit `https://dorn.haus`.
To test the Caddy VIP directly from a machine that trusts the public certificate:

```sh
curl -fsS --resolve dorn.haus:443:192.168.1.43 https://dorn.haus/api/healthcheck
```

Verify the dashboard's loopback port is not reachable over the network and that the TLS port rejects connections from non-Caddy hosts and clients without an authorized certificate.

## Troubleshooting

Check `journalctl -u homepage-dashboard -u homepage-tls -u issue-tls-certificate` on `rosa` and `journalctl -u caddy` on the active Caddy peer.
Check node certificate issuance, the cluster CA and hostname if the upstream TLS connection fails.
