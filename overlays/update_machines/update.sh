#!/usr/bin/env bash

set -euo pipefail

readonly machines_json="@machinesJson@"
readonly reboot_timeout="${REBOOT_TIMEOUT:-300}"
readonly journal_vacuum_time="${JOURNAL_VACUUM_TIME:-2d}"
readonly ssh_opts=(
  -T
  -o BatchMode=yes
  -o ConnectTimeout=5
  -o ServerAliveInterval=10
  -o ServerAliveCountMax=3
)

usage() {
  echo "Usage: update-machines <build|update|cleanup|ping> [--reboot] [machine ...]" >&2
  exit 2
}

if [[ $# -lt 1 ]]; then
  usage
fi

if [[ ! "$reboot_timeout" =~ ^[1-9][0-9]*$ ]]; then
  echo "REBOOT_TIMEOUT must be a positive integer, got: $reboot_timeout" >&2
  exit 2
fi

if [[ ! "$journal_vacuum_time" =~ ^[1-9][0-9]*[smhdw]$ ]]; then
  echo "JOURNAL_VACUUM_TIME must match <number><s|m|h|d|w>, got: $journal_vacuum_time" >&2
  exit 2
fi

cmd=$1
shift

reboot=0
machines=()
parsing_opts=1
for arg in "$@"; do
  if [[ "$parsing_opts" -eq 1 ]]; then
    case "$arg" in
      --)
        parsing_opts=0
        continue
        ;;
      --reboot)
        if [[ "$cmd" != "update" ]]; then
          echo "--reboot is only valid with 'update'" >&2
          exit 2
        fi
        reboot=1
        continue
        ;;
      -h | --help)
        usage
        ;;
      -*)
        echo "Unknown option: $arg" >&2
        exit 2
        ;;
      *)
        machines+=("$arg")
        ;;
    esac
  else
    machines+=("$arg")
  fi
done

case "$cmd" in
  build | update | cleanup | ping) ;;
  *)
    usage
    ;;
esac

if [[ ${#machines[@]} -eq 0 ]]; then
  machines=(@orderedMachinesEscaped@)
fi

lookup_ip() {
  local machine=$1
  jq -er --arg m "$machine" '.[$m]' "$machines_json" 2>/dev/null || {
    echo "Unknown machine: $machine" >&2
    exit 2
  }
}

# Validate all requested machine names before building or updating anything.
for machine in "${machines[@]}"; do
  lookup_ip "$machine" >/dev/null
done

build_machines() {
  local machine
  for machine in "$@"; do
    echo "==> Building $machine"
    clan machines build --no-link "$machine"
  done
}

reboot_and_wait() {
  local machine=$1
  local ip=$2
  local old_boot_id new_boot_id deadline remaining rc state

  old_boot_id="$(ssh "${ssh_opts[@]}" "root@$ip" cat /proc/sys/kernel/random/boot_id)"
  if [[ -z "$old_boot_id" ]]; then
    echo "Failed to read current boot_id from $machine ($ip)" >&2
    exit 1
  fi

  echo "==> Rebooting $machine ($ip)"
  rc=0
  ssh "${ssh_opts[@]}" "root@$ip" 'systemctl reboot' || rc=$?
  if [[ $rc -ne 0 && $rc -ne 255 ]]; then
    echo "Failed to trigger reboot on $machine (ssh exit $rc)" >&2
    exit "$rc"
  fi

  echo "==> Waiting for $machine ($ip) to boot on port 22..."
  deadline=$((SECONDS + reboot_timeout))
  while true; do
    remaining=$((deadline - SECONDS))
    if ((remaining <= 0)); then
      echo "Timed out after ${reboot_timeout}s waiting for $machine ($ip) to reboot" >&2
      exit 1
    fi
    if new_boot_id="$(timeout "$remaining" ssh "${ssh_opts[@]}" "root@$ip" 'test -d /run/systemd/system && cat /proc/sys/kernel/random/boot_id' 2>/dev/null)" \
      && [[ -n "$new_boot_id" && "$new_boot_id" != "$old_boot_id" ]]; then
      break
    fi
    remaining=$((deadline - SECONDS))
    if ((remaining > 0)); then
      sleep "$((remaining < 5 ? remaining : 5))"
    fi
  done

  echo "==> Verifying systemd health on $machine ($ip)..."
  remaining=$((deadline - SECONDS))
  if ((remaining <= 0)); then
    echo "Timed out after ${reboot_timeout}s waiting for $machine ($ip) to become healthy" >&2
    exit 1
  fi
  rc=0
  state="$(timeout "$remaining" ssh "${ssh_opts[@]}" "root@$ip" 'systemctl is-system-running --wait' 2>&1)" || rc=$?
  if [[ $rc -eq 124 ]] || ((SECONDS >= deadline)); then
    echo "Timed out after ${reboot_timeout}s waiting for $machine ($ip) to become healthy" >&2
    exit 1
  fi
  if [[ $rc -ne 0 ]]; then
    echo "Systemd unhealthy on $machine after reboot (state: $state):" >&2
    remaining=$((deadline - SECONDS))
    if ((remaining > 0)); then
      timeout "$remaining" ssh "${ssh_opts[@]}" "root@$ip" 'systemctl --failed --no-pager' >&2 || true
    fi
    exit 1
  fi
  echo "==> $machine is back up and healthy ($state)"
}

cleanup_machine() {
  local machine=$1
  local ip=$2

  echo "==> Cleaning up $machine ($ip)"
  printf '%s\n' "$journal_vacuum_time" |
    ssh "${ssh_opts[@]}" "root@$ip" \
      'set -euo pipefail; IFS= read -r vacuum_time; journalctl --vacuum-time="$vacuum_time"; nix-collect-garbage -d; nix store optimise; df -h /'
}

case "$cmd" in
  build)
    build_machines "${machines[@]}"
    ;;
  update)
    build_machines "${machines[@]}"
    for machine in "${machines[@]}"; do
      echo "==> Updating $machine"
      clan machines update "$machine" --build-host localhost
      if [[ "$reboot" -eq 1 ]]; then
        ip="$(lookup_ip "$machine")"
        reboot_and_wait "$machine" "$ip"
      fi
    done
    ;;
  cleanup)
    for machine in "${machines[@]}"; do
      ip="$(lookup_ip "$machine")"
      cleanup_machine "$machine" "$ip"
    done
    ;;
  ping)
    failed=0
    declare -A pinged=()
    for machine in "${machines[@]}"; do
      if [[ -v "pinged[$machine]" ]]; then
        continue
      fi
      pinged["$machine"]=1
      ip="$(lookup_ip "$machine")"
      if ping -c 1 "$ip" >/dev/null 2>&1; then
        echo "==> $machine ($ip) is reachable"
      else
        echo "==> $machine ($ip) is unreachable" >&2
        failed=1
      fi
    done
    exit "$failed"
    ;;
  *)
    usage
    ;;
esac
