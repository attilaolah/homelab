# Pocket ID

Related: [PostgreSQL operations](postgres_operations.md), [Garage S3](garage.md), [Caddy HTTPS](caddy.md), [PKI overview](../pki/overview.md), [Index](../index.md).

`aloe` runs [Pocket ID](https://pocket-id.org/) (tagged `pocket_id` in `inventory/data.nix`), exposed externally as `https://auth.dorn.haus` through the Caddy VRRP peers (`aria` and `ilex`).

## Architecture

Pocket ID supports native TLS 1.3, but does not natively support mutual TLS client certificate authentication.
To enforce mTLS on `aloe` without adding a heavy reverse proxy:

1. **`pocket-id-tls.service` (`stunnel`)**: listens on `192.168.1.116:1411` (firewall and systemd `IPAddressAllow` restricted to the `caddy` hosts `aria` and `ilex`), terminates TLS 1.3+ mTLS using `aloe`'s short-lived internal PKI certificate (`/run/pki/tls/tls.{crt,key}`), verifies client certificates against the cluster's cold ML-DSA-65 root CA (`tls-ca`), requires a matching client DNS SAN (`aria.node.dorn.haus` or `ilex.node.dorn.haus`), and forwards plaintext HTTP to `/run/pocket-id/pocket-id.sock`.
2. **`pocket-id.service`**: listens on the private Unix socket `/run/pocket-id/pocket-id.sock` (`0660 pocket-id:pocket-id`), with uploads in the `pocket-id` Garage bucket.

Pocket ID connects to the writable Patroni leader using its dedicated PostgreSQL database and role, client certificate, password, and hostname verification.
It accesses Garage directly over HTTPS using the cluster CA and node hostname, with path-style requests in region `garage` and a dedicated S3 key; Garage does not use mTLS.

Certificate issuance and renewal are managed solely by `issue-tls-certificate.service` and `issue-tls-certificate.timer` (every 2 days for 8-day certificates):

- On `aloe`, `issue-tls-certificate.service` triggers `systemctl --no-block try-reload-or-restart pocket-id-tls.service` (sending `SIGHUP` to `stunnel` so it loads the renewed certificate).
  If `stunnel` starts before the initial certificate is on disk at boot, systemd retries it every 10 seconds until issuance succeeds.
  Pocket ID starts with any usable existing certificate even if issuance fails.
  Successful issuance restarts Pocket ID if it is active or starting, or starts it if it has failed or is inactive; PostgreSQL still verifies the client certificate.
  During maintenance, stop the issuance timer and do not manually run issuance while Pocket ID must remain stopped.
- On `aria` and `ilex`, `issue-tls-certificate.service` reloads `caddy.service` via its local Unix admin socket (`/run/caddy/admin.sock`) without dropping keepalived/VRRP when Caddy is active, or clears a failed state and starts `caddy.service` and `keepalived.service` if Caddy previously failed waiting for its initial certificate.

## Procedure

1. Generate `aloe`'s per-machine encryption key (encrypted to `aloe` and the operator admin key via Clan SOPS):

   ```sh
   clan vars generate aloe --generator pocket-id
   ```

2. Generate the PostgreSQL password and retrieve it in a private terminal:

   ```sh
   clan vars generate aloe --generator pocket-id-postgres
   clan vars get aloe pocket-id-postgres/password
   ```

   Find the current leader using [PostgreSQL verification](postgres_operations.md#verification), then connect to its inventory IP:

   ```sh
   ssh -t root@<leader-ip> psql -X -U postgres -d postgres
   ```

   In `psql`, create the role, set its password using the generated value at both prompts, and create its database:

   ```sql
   CREATE ROLE pocket_id LOGIN;
   \password pocket_id
   CREATE DATABASE pocket_id OWNER pocket_id;
   ```

   Keep the displayed password private and clear it from the terminal afterward.
   Do not regenerate it without coordinating a database password change and redeployment.
   If provisioning is interrupted, inspect the role and database before retrying.

3. Store the MaxMind license key for GeoLite2 City lookups (enter it at the hidden prompt):

   ```sh
   clan vars generate aloe --generator maxmind --regenerate
   ```

   `MAXMIND_LICENSE_KEY` is loaded into `services.pocket-id.credentials` via systemd `LoadCredential` (Pocket ID will not start until this credential is generated and deployed).
   To rotate the key later, rerun the same command, commit, redeploy `aloe`, and restart `pocket-id.service` so systemd reloads the updated credential (`clan ssh aloe -c systemctl restart pocket-id.service`).
   Pocket ID downloads `GeoLite2-City.mmdb` asynchronously into `/var/lib/pocket-id/cache` on startup and refreshes it every 14 days.

4. Deploy Garage on `sida` and verify its TLS endpoint as described in [Garage setup](garage.md#procedure) and [verification](garage.md#verification) before deploying `aloe`.
   Create the `pocket-id` bucket and a dedicated key on `sida`, and grant that key read and write access.
   Keep both values from `garage key create` private, then import them at the hidden prompts:

   ```sh
   clan vars generate aloe --generator pocket-id-s3
   ```

   Enter the access key ID and secret access key at their respective prompts.
   Both are stored as encrypted Clan secrets and loaded as systemd credentials.
   To rotate them, create and authorize a new Garage key, rerun the generator with `--regenerate`, commit the encrypted variables, redeploy `aloe`, and restart `pocket-id.service` with `clan ssh aloe -c systemctl restart pocket-id.service`.
   Before revoking the old key, follow [verification](#verification) to confirm `pocket-id.service` reports `active` and that an image can be uploaded and retrieved using the new key; do not rely on the restart command's exit status.

5. After the database and bucket are ready, commit the encrypted variables under `vars/per-machine/aloe/pocket-id/`, `vars/per-machine/aloe/pocket-id-s3/`, `vars/shared/pocket-id-postgres/`, and `vars/shared/maxmind/`.
6. For a fresh installation, block external access to `auth.dorn.haus` before deploying `aloe` and keep it blocked while the database has no users.
   Do not assume leaving the Caddy peers unchanged blocks an already configured route.

   ```sh
   task update -- aloe
   ```

7. Create the initial admin account directly on `aloe` over its private Unix socket while external access is blocked (as soon as any user exists in the `users` table, `/setup` and `/api/signup/setup` are permanently closed):

   ```sh
   clan ssh aloe -c bash -c '
     curl -fsS --unix-socket /run/pocket-id/pocket-id.sock \
       -H "Content-Type: application/json" \
       -d "{\"username\":\"<user>\",\"email\":\"<email>\",\"firstName\":\"<first>\",\"lastName\":\"<last>\"}" \
       http://localhost/api/signup/setup
   '
   ```

8. Once the initial admin user exists, deploy the Caddy peers and remove the external access block to expose `https://auth.dorn.haus` over mTLS:

   ```sh
   task update -- aria ilex
   ```

   This builds both peers first, then updates them sequentially in the specified order.

9. Ensure DNS for `auth.dorn.haus` points to the Caddy VIP (`192.168.1.43`, or the public IPv6/Cloudflare edge routing to it) and wait for Caddy to issue the Let's Encrypt certificate via Cloudflare DNS-01.
10. Generate a one-time login link using the [recovery procedure](#recovery-and-reset), open it in your browser, and enroll the admin passkey.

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
Check that uploading and retrieving an image in Pocket ID succeeds; the S3 backend may not report configuration errors until a file operation.

Verify mTLS enforcement directly from `aria` (should succeed) and from a non-Caddy host or without a client certificate (should fail):

```sh
clan ssh aria -c curl -fsS --tlsv1.3 \
  --cacert /etc/ssl/certs/ca-bundle.crt \
  --cert /run/pki/tls/tls.crt \
  --key /run/pki/tls/tls.key \
  https://aloe.node.dorn.haus:1411/healthz -w '%{http_code}\n'
```

## Recovery and reset

- **Lost passkeys:** with `pocket-id.service` running, use its generated environment file and private PostgreSQL passfile to mint a login link with passkey enrollment enabled.
  This avoids placing the encryption key or database password in the command line.
  Run on `aloe`, replacing `<user>`:

  ```sh
  clan ssh aloe -c bash -c '
    set -eu
    systemctl is-active --quiet pocket-id.service
    envfile=$(systemctl show pocket-id.service -p EnvironmentFiles --value | sed -n "s/.*\(\/nix\/store\/[^ ]*-pocket-id-env-vars\).*/\1/p")
    test -n "$envfile" && test -r "$envfile"
    systemd-run --pipe --wait --quiet \
      -p User=pocket-id -p Group=pocket-id -p SupplementaryGroups=tls \
      -p WorkingDirectory=/var/lib/pocket-id -p "EnvironmentFile=$envfile" \
      -p LoadCredential=ENCRYPTION_KEY_FILE:/run/secrets/vars/per-machine/aloe/pocket-id/encryption-key \
      -E PATH=/run/current-system/sw/bin -E PGPASSFILE=/run/pocket-id-db/pgpass \
      /run/current-system/sw/bin/bash -c "export ENCRYPTION_KEY=\"\$(systemd-creds cat ENCRYPTION_KEY_FILE)\"; exec /run/current-system/sw/bin/pocket-id one-time-access-token <user>"
  '
  ```

  Open the printed `https://auth.dorn.haus/lc/<token>` link in your browser and enroll a passkey.
  Treat the one-hour link as a secret.

- **Database recovery:** restore a tested database backup, the corresponding encryption key, and the Garage bucket from its tested backup while the service is stopped.
  Deleting `/var/lib/pocket-id/data` does not reset the database.
