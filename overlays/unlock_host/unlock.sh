#!/usr/bin/env bash

set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: unlock-host <machine>" >&2
  exit 2
fi

machine=$1
ip=$(jq -er --arg m "$machine" '.[$m]' "@machinesJson@" 2>/dev/null) || {
  echo "Unknown machine: $machine" >&2
  exit 2
}

if [[ -n ${CLAN_DIR:-} ]]; then
  clan_dir=$CLAN_DIR
else
  clan_dir=$(git rev-parse --show-toplevel)
fi

host_key_file="$clan_dir/vars/per-machine/$machine/initrd-ssh/ssh_host_mldsa44_ed25519_key.pub/value"
if [[ ! -s $host_key_file ]]; then
  echo "Missing initrd SSH public host key: $host_key_file" >&2
  exit 1
fi

known_hosts=$(mktemp "/tmp/unlock-host-$machine.XXXXXX")
cleanup() {
  rm -f "$known_hosts"
}
trap cleanup EXIT
chmod 600 "$known_hosts"
host_key=$(<"$host_key_file")
printf '[%s]:2222 %s\n' "$ip" "$host_key" > "$known_hosts"

clan vars get "$machine" luks/passphrase |
  python3 "@unlockScript@" "$ip" "$known_hosts"
