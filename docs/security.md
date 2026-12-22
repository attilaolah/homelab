## SOPS

Clan manages machine secrets with sops.

This Clan cluster was created with a classical age key. The first 10 machines were added with classical keys.

In [#722] (2026-12-22), I replaced the operator key with a post-quantum age key, which no longer lives at the repo root
by default. It is used as a fallback in case I need to access the secrets without the GPG key available. The primary
operator encryption target is the GPG key `07E6C0643FD142C3`.

[#722]: https://github.com/attilaolah/homelab/pull/722

I also added a second GPG `[E]` encryption subkey, type `ky1024_cv448`, next to my existing `rsa4096` subkey (which
expires on 2027-03-26 anyway). This resulted in another SOPS rotation of all secrets, so they are encrypted to the new
hybrid subkey new.
