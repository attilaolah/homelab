# The Locker

> AKA Attila's homelab, running on commodity hardware in a locker (yes, an actual locker).

![CodeRabbit Pull Request Reviews](https://img.shields.io/coderabbit/prs/github/attilaolah/homelab?labelColor=171717&color=FF570A&link=https%3A%2F%2Fcoderabbit.ai&label=CodeRabbit+Reviews)

## 📖 Overview

This repository contains Infrastructure as Code (IaC) and GitOps config files for managing my hobby cluster in the basement.
Inspired by popular repos like [toboshii/home-ops], it started out as a hybrid Talos/Alpine Kubernetes cluster, but then got converted to Clan to better utilise the machines with wildly different specs.
See [Cluster evolution](docs/architecture/cluster_evolution.md) for the background.

- **🛠️ Unconventional hardware:** As much as I enjoy automating the software infrastructure, I also really like building custom hardware to power it all.
  I spend maybe half the time in front of the ⌨️ keyboard and half the time using 🪚🪛 power tools.
- **🌳 Low footprint:** All of the nodes are either old machines I am no longer using, or used machines I bought for next to nothing.
  Many use passive cooling and have no moving parts at all.

## 🧑‍💻️ Dev/Ops

All commands in this repository's documentation must be run from inside the `direnv` development shell.
With `nix` and `direnv` configured, entering the repository executes `.envrc`, which activates the Nix flake development shell (`use flake`) and loads local environment configuration.
After modifying `.envrc` or `flake.nix`, run `direnv reload`.

Common cluster operations are exposed via `Taskfile.yaml` (`task --list`); see [Tasks](docs/operations/tasks.md).

## 📚 Documentation

The docs are organised as a small wiki.
Start at the [documentation index](docs/index.md):

- [Cluster evolution](docs/architecture/cluster_evolution.md): Talos/Kubernetes origins and the move to Clan, NixOS and Systemd
- [IPv6 networking](docs/architecture/ipv6_networking.md): dual-stack addressing, ISP pinholing and Cloudflare
- [Operations](docs/operations/tasks.md): tasks, rollout conventions, [adding a host](docs/operations/hostnames.md)
- [Security](docs/security/sops_and_keys.md): SOPS keys and [secret rotation](docs/security/secret_rotation.md)
- [Storage](docs/storage/luks_overview.md): LUKS, initrd unlock, Clevis + [Tang](docs/storage/tang.md)
- [PKI](docs/pki/overview.md): root CA, ACME servers and clients
- [Services](docs/services/caddy.md): Caddy, Pocket ID, [PostgreSQL](docs/services/postgres.md), Tailscale

## 💡 Inspiration

Much of this was inspired by a number of similar repos:

- [toboshii/home-ops]
- [onedr0p/home-ops](https://github.com/onedr0p/home-ops)
- [Euvaz/GitOps-Home](https://github.com/Euvaz/GitOps-Home)

[toboshii/home-ops]: https://github.com/toboshii/home-ops
