# Tailscale onboarding

Related: [Secret rotation](../security/secret_rotation.md), [Index](../index.md).

## Procedure

All inventory machines join Tailscale using an auth key that assigns `tag:locker`.
Before deploying, configure `tag:locker` and its tag owners in the tailnet policy, then create a **reusable**, non-ephemeral auth key tagged with `tag:locker` in the Tailscale admin console.
The key must be authorized to assign the tag.

Generate the shared Clan variable interactively, entering the key at the hidden prompt (do not put the key in a command, shell history, or Nix configuration):

```sh
clan vars generate iris --generator tailscale --regenerate
```

Deploy each host using `clan machines update <host>`.
The encrypted shared secret is distributed to all machines; the cleartext key is kept out of the Nix store.
A shared reusable key simplifies onboarding but compromise of any host or authorized secret recipient permits enrollment of other tagged devices until the key is revoked or expires.
Use a short-lived key, restrict secret access and tailnet policy, and revoke or rotate the key when appropriate.
An expired or revoked key must be replaced before a host needs to authenticate again; existing authenticated nodes normally continue to work.
To replace it, run `clan vars generate iris --generator tailscale --regenerate`, enter the new key at the prompt, and update all hosts again.

The NixOS autoconnect service uses the tagged key when authentication is required.
The key assigns `tag:locker` at authentication; restarting an already authenticated node does not reassign its tags.

## Troubleshooting

Autoconnect exits after Tailscale reaches `Running`, so it does not monitor for later authentication failures.
If a host enters `NeedsLogin` while `tailscaled` is running, access it by another route and ensure its deployed key is still valid (replace and deploy it as above if necessary).
On the affected host, run:

```sh
sudo systemctl restart tailscaled-autoconnect.service
```

This reruns autoconnect without restarting `tailscaled`; it reads the deployed key and authenticates when needed.
Check `tailscale status` and `systemctl status tailscaled-autoconnect.service` for the result.
