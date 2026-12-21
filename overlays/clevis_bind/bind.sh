#!/usr/bin/env bash

set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: clevis-bind <machine>" >&2
  exit 2
fi

machine=$1
machines=(@machinesEscaped@)
tang_host=@tangHost@
tang_url=@tangUrl@

matched=0
for host in "${machines[@]}"; do
  if [[ "$host" == "$machine" ]]; then
    matched=1
    break
  fi
done

if [[ $matched -ne 1 ]]; then
  echo "Unknown machine '$machine' (known: ${machines[*]})" >&2
  exit 2
fi

umask 077
work="$(mktemp -d "/tmp/clevis-bind-$machine.XXXXXX")"
passphrase="$work/passphrase"
sig_jwk="$work/sig.jwk"

cleanup() {
  rm -rf "$work"
}
trap cleanup EXIT

clan vars get "$tang_host" tang-keys/sig.jwk > "$sig_jwk"
if [[ ! -s "$sig_jwk" ]]; then
  echo "Missing shared tang-keys/sig.jwk; provision Tang keys first" >&2
  exit 1
fi

tang_thp="$(jose jwk thp -i "$sig_jwk")"
if [[ ! "$tang_thp" =~ ^[A-Za-z0-9_-]+$ ]]; then
  echo "Unexpected Tang signing key thumbprint: $tang_thp" >&2
  exit 1
fi

clan vars get "$machine" luks/passphrase > "$passphrase"
if [[ ! -s "$passphrase" ]]; then
  echo "Missing luks/passphrase for $machine" >&2
  exit 1
fi

# Pipe the cold LUKS passphrase on stdin; it is never written to disk or passed as a CLI argument on the host.
# shellcheck disable=SC2016
{
  tr -d '\r\n' < "$passphrase"
  printf '\n'
} | clan ssh "$machine" -c bash -c '
  set -euo pipefail
  tang_url=$1
  tang_thp=$2

  if ! command -v clevis >/dev/null 2>&1; then
    echo "clevis is not installed on $(hostname); deploy first with: clan machines update $(hostname) --build-host localhost" >&2
    exit 1
  fi

  dev="$(cryptsetup status cryptroot | sed -n "s/^[[:space:]]*device:[[:space:]]*//p")"
  if [[ -z "$dev" || ! -b "$dev" ]]; then
    echo "Could not resolve LUKS backing device for cryptroot" >&2
    exit 1
  fi

  existing="$(clevis luks list -d "$dev")"
  if [[ -n "$existing" ]]; then
    echo "Refusing to bind $dev: existing Clevis binding(s) found:" >&2
    printf "%s\n" "$existing" >&2
    exit 1
  fi

  cfg="$(printf "{\"url\":\"%s\",\"thp\":\"%s\"}" "$tang_url" "$tang_thp")"
  clevis luks bind -d "$dev" -k - tang "$cfg"
  echo "Bound $dev:"
  clevis luks list -d "$dev"
' _ "$tang_url" "$tang_thp"
