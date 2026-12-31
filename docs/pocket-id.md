# Pocket ID

`aloe` runs [Pocket ID](https://pocket-id.org/) (tagged `pocket_id` in
`inventory/data.nix`), exposed externally as `https://auth.dorn.haus` through
the Caddy VRRP peers (`aria` and `ilex`).

## Architecture

Pocket ID 3.5.0 supports native TLS 1.3, but does not natively support mutual
TLS client certificate authentication. To enforce mTLS on `aloe` without adding
a heavy reverse proxy:

1. **`pocket-id-tls.service` (`stunnel`)**: listens on `192.168.1.116:1411`
   (firewall and systemd `IPAddressAllow` restricted to the `caddy` hosts `aria`
   and `ilex`), terminates TLS 1.3+ mTLS using `aloe`'s short-lived internal PKI
   certificate (`/run/pki/tls/tls.{crt,key}`), verifies client certificates
   against the cluster's cold ML-DSA-65 root CA (`tls-ca`), requires a matching
   client DNS SAN (`aria.node.dorn.haus` or `ilex.node.dorn.haus`), and forwards
   plaintext HTTP to `/run/pocket-id/pocket-id.sock`.
2. **`pocket-id.service`**: listens on the private Unix socket
   `/run/pocket-id/pocket-id.sock` (`0660 pocket-id:pocket-id`, SQLite under
   `/var/lib/pocket-id` on LUKS2).

Certificate issuance and renewal are managed solely by
`issue-tls-certificate.service` and `issue-tls-certificate.timer` (every 2 days
for 8-day certificates):

- On `aloe`, `issue-tls-certificate.service` triggers
  `systemctl --no-block try-reload-or-restart pocket-id-tls.service` (sending
  `SIGHUP` to `stunnel` so it loads the renewed certificate). If `stunnel`
  starts before the initial certificate is on disk at boot, systemd retries it
  every 10 seconds until issuance succeeds.
- On `aria` and `ilex`, `issue-tls-certificate.service` reloads `caddy.service`
  via its local Unix admin socket (`/run/caddy/admin.sock`) without dropping
  keepalived/VRRP when Caddy is active, or clears a failed state and starts
  `caddy.service` and `keepalived.service` if Caddy previously failed waiting
  for its initial certificate.

## Initial rollout

1. Generate `aloe`'s per-machine encryption key (encrypted to `aloe` and the
   operator admin key via Clan SOPS):

   ```sh
   clan vars generate aloe --generator pocket-id
   ```

2. Store the MaxMind license key for GeoLite2 City lookups (enter it at the
   hidden prompt):

   ```sh
   clan vars generate aloe --generator maxmind --regenerate
   ```

   `MAXMIND_LICENSE_KEY` is loaded into `services.pocket-id.credentials` via
   systemd `LoadCredential` (Pocket ID will not start until this credential is
   generated and deployed). To rotate the key later, rerun the same command,
   commit, redeploy `aloe`, and restart `pocket-id.service` so systemd reloads
   the updated credential (`clan ssh aloe -c systemctl restart pocket-id.service`).
   Pocket ID downloads `GeoLite2-City.mmdb` asynchronously into
   `/var/lib/pocket-id/cache` on startup and refreshes it every 14 days.

3. Commit the generated encrypted variables under
   `vars/per-machine/aloe/pocket-id/` and `vars/shared/maxmind/`.
4. Deploy **only** `aloe` first, before updating the Caddy peers, so
   `auth.dorn.haus` is not yet exposed externally while the database has no
   users:

   ```sh
   clan machines update aloe --build-host localhost
   ```

5. Create the initial admin account directly on `aloe` over its private Unix
   socket while Caddy does not yet expose Pocket ID (as soon as any user exists
   in the `users` table, `/setup` and `/api/signup/setup` are permanently
   closed):

   ```sh
   clan ssh aloe -c bash -c '
     curl -fsS --unix-socket /run/pocket-id/pocket-id.sock \
       -H "Content-Type: application/json" \
       -d "{\"username\":\"<user>\",\"email\":\"<email>\",\"firstName\":\"<first>\",\"lastName\":\"<last>\"}" \
       http://localhost/api/signup/setup
   '
   ```

6. Once the initial admin user exists, deploy the Caddy peers to expose
   `https://auth.dorn.haus` over mTLS:

   ```sh
   clan machines update aria ilex --build-host localhost
   ```

7. Ensure DNS for `auth.dorn.haus` points to the Caddy VIP (`192.168.1.43`, or
   the public IPv6/Cloudflare edge routing to it) and wait for Caddy to issue
   the Let's Encrypt certificate via Cloudflare DNS-01.

8. Generate a 1-hour one-time login link on `aloe` and open the printed
   `https://auth.dorn.haus/lc/<token>` URL in your browser to enroll your admin
   passkey(s):

   ```sh
   clan ssh aloe -c bash -c '
     systemd-run --pipe --wait --quiet \
       -p User=pocket-id -p Group=pocket-id \
       -p WorkingDirectory=/var/lib/pocket-id \
       -p LoadCredential=ENCRYPTION_KEY_FILE:/run/secrets/vars/per-machine/aloe/pocket-id/encryption-key \
       -E PATH=/run/current-system/sw/bin \
       -E APP_URL=https://auth.dorn.haus \
       /run/current-system/sw/bin/bash -c "export ENCRYPTION_KEY=\"\$(systemd-creds cat ENCRYPTION_KEY_FILE)\"; exec /run/current-system/sw/bin/pocket-id one-time-access-token <user>"
   '
   ```

## Verification

Confirm both services are active on `aloe`:

```sh
clan ssh aloe -c systemctl is-active pocket-id.service pocket-id-tls.service
```

Verify end-to-end through Caddy:

```sh
curl -fsSI --resolve auth.dorn.haus:443:192.168.1.43 https://auth.dorn.haus/healthz
```

Expected: HTTP `204`.

Verify mTLS enforcement directly from `aria` (should succeed) and from a
non-Caddy host or without a client certificate (should fail):

```sh
clan ssh aria -c curl -fsS --tlsv1.3 \
  --cacert /etc/ssl/certs/ca-bundle.crt \
  --cert /run/pki/tls/tls.crt \
  --key /run/pki/tls/tls.key \
  https://aloe.node.dorn.haus:1411/healthz -w '%{http_code}\n'
```

## Recovery and reset

- **Lost passkeys:** reuse the transient-service
  `/run/current-system/sw/bin/pocket-id one-time-access-token <user>` command
  from step 8 above to mint a 1-hour login link
  (`https://auth.dorn.haus/lc/<token>`) with passkey enrollment enabled.
- **Reset to a blank database:** block external traffic first, then stop
  `pocket-id.service` on `aloe`, remove `/var/lib/pocket-id/data` (keeping
  `/var/lib/pocket-id/cache` avoids re-downloading `GeoLite2-City.mmdb`), and
  start it again:

  ```sh
  clan ssh aloe -c bash -c 'systemctl stop pocket-id.service && rm -rf /var/lib/pocket-id/data && systemctl start pocket-id.service'
  ```
