# Tasks

Related: [Rollout conventions](rollout_conventions.md), [LUKS initrd unlock](../storage/luks_initrd_unlock.md), [Index](../index.md).

Common cluster operations are exposed via `Taskfile.yaml` (`task --list`).
All tasks must run from the `direnv` development shell; they read `UPDATE_MACHINES` and `UNLOCK_HOST` from the environment (run `direnv reload` after changing `flake.nix`).
Tasks are thin wrappers: the logic lives in Nix-built scripts under `overlays/update_machines/` and `overlays/unlock_host/`, which are intentionally not on `PATH`.

## Commands

<!-- prettier-ignore -->
| Command | Effect |
| --- | --- |
| `task build` | Build all machines with `clan machines build --no-link`, one at a time |
| `task update` | Build all machines, then `clan machines update <host> --build-host localhost` one at a time, stopping at the first failure |
| `task update:reboot` | Like `task update`, but reboot each host after its update and wait until it is healthy before continuing |
| `task cleanup` | On each host: `journalctl --vacuum-time`, `nix-collect-garbage -d`, `nix store optimise` |
| `task ping` | Send one ICMP echo request to each host's inventory IP and report reachability |
| `task unlock -- <machine>` | Unlock a LUKS-encrypted host over initrd SSH (see [Initrd unlock](../storage/luks_initrd_unlock.md)) |

Use `task update rosa` or `task update acer unio` to build and update only those machines.
The same positional shortcut works for `update:reboot`.
Pass machine names after `--` for any machine task, for example `task update:reboot -- acer hoya` or `task ping -- rosa`.
All selected names are validated before any builds or updates; unknown names fail without touching any hosts.
The shortcut applies only when `update` or `update:reboot` is the first argument and every following argument is a host name.
In this form all trailing names are hosts, even if they match task names; flags, variable assignments and multiple tasks cannot be mixed with hosts.
Variable assignments without hosts, such as `task update FOO=bar`, retain their usual Task behavior.
The shortcut rejects `CLI_ARGS` assignments because they bypass host argument validation; use `--` to pass hosts instead.
For other Task flags or multiple tasks, put a flag before the task names (for example `task --silent update ping`), and use `--` to pass host names.
`task ping` checks every selected host even if one fails, and exits nonzero if any host is unreachable.
On Linux the task supplies `ping`; on macOS it uses the system `ping`.
Selected hosts are checked in the order given, and all names are validated before any probe is sent.
Test update, reboot, and cleanup on a single host before running them across the fleet.
Cleanup deletes older Nix generations, removing those rollback options.

## Host order

Without arguments, tasks go through hosts in this order:

1. `acer` first.
2. The other TPM/Tang nodes (`hoya`, `inga`, `iris`).
3. All remaining hosts alphabetically (`aloe`, `aria`, `ilex`, `rosa`, `unio`).
4. `sida` last.

Builds run sequentially because Clan sometimes has locking issues with parallel builds.

## Reboot verification

`task update:reboot` records the host's `boot_id`, runs `systemctl reboot`, then polls over SSH until the `boot_id` changes and `systemd` is running.
Waiting for the new `boot_id` ensures the check does not pass against the initrd's network stack.
It then runs `systemctl is-system-running --wait` and prints `systemctl --failed` if the system is degraded.
The boot and health checks share the `REBOOT_TIMEOUT` deadline.

## Environment variables

<!-- prettier-ignore -->
| Variable | Default | Meaning |
| --- | --- | --- |
| `REBOOT_TIMEOUT` | `300` | Seconds to wait for a host to come back after a reboot |
| `JOURNAL_VACUUM_TIME` | `2d` | Journal retention used by `task cleanup` (`<number><s/m/h/d/w>`) |

## Troubleshooting

- **`Run inside direnv shell` or missing variable errors:** run `direnv reload`, then retry.
- **Host fails to unlock after reboot:** use `task unlock -- <machine>` if Clevis/Tang could not unlock it (see [Clevis + Tang enrolment](../storage/clevis_tang_enrolment.md)).
