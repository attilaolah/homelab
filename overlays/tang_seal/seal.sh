#!/usr/bin/env bash

set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: tang-seal <machine>" >&2
  exit 2
fi

machine=$1
tang_hosts=(@tangHostsEscaped@)

matched=0
for host in "${tang_hosts[@]}"; do
  if [[ "$host" == "$machine" ]]; then
    matched=1
    break
  fi
done

if [[ $matched -ne 1 ]]; then
  echo "Machine '$machine' is not in the 'tang' inventory tag (known: ${tang_hosts[*]})" >&2
  exit 2
fi

umask 077
work="$(mktemp -d "/tmp/tang-seal-$machine.XXXXXX")"
vars_list="$work/vars.list"
sealed="$work/key.sealed"
keys_jwe="$work/keys.jwe"

cleanup() {
  rm -rf "$work"
}
trap cleanup EXIT

if ! clan vars list "$machine" > "$vars_list"; then
  echo "Failed to list variables for $machine; refusing to seal Tang keys" >&2
  exit 1
fi

existing_count="$(grep -E '^tang/(key\.sealed|keys\.jwe):' "$vars_list" | grep -cvE ': <not set>$' || true)"
if [[ $existing_count -ge 2 ]]; then
  echo "Refusing to overwrite existing tang/{key.sealed,keys.jwe} for $machine" >&2
  exit 1
elif [[ $existing_count -eq 1 ]]; then
  echo "Incomplete tang/{key.sealed,keys.jwe} pair found for $machine; overwriting to recover" >&2
fi

mkdir -p "$work/keys"
clan vars get "$machine" tang-keys/sig.jwk > "$work/keys/sig.jwk"
clan vars get "$machine" tang-keys/exc.jwk > "$work/keys/exc.jwk"
if [[ ! -s "$work/keys/sig.jwk" || ! -s "$work/keys/exc.jwk" ]]; then
  echo "Missing shared tang-keys/{sig,exc}.jwk; run 'clan vars generate $machine --generator tang-keys' first" >&2
  exit 1
fi

tar -C "$work/keys" -cf "$work/keys.tar" sig.jwk exc.jwk

wrap_key="$(jose jwk gen -i '{"kty":"oct","bytes":32}' | jq -r .k)"
printf '{"kty":"oct","k":"%s"}\n' "$wrap_key" |
  jose jwe enc -I "$work/keys.tar" -k - -o "$keys_jwe"

# Pipe only the 43-byte random wrapping key to the host TPM; cold Tang keys never leave localhost.
# shellcheck disable=SC2016
printf '%s' "$wrap_key" | base64 -w0 | clan ssh "$machine" -c bash -c '
  set -euo pipefail
  umask 077
  tmp="$(mktemp -d /run/tang-seal.XXXXXX)"
  cleanup_remote() {
    rm -rf "$tmp"
  }
  trap cleanup_remote EXIT

  tr -d "\r\n" | base64 -d > "$tmp/key"
  if [[ ! -s "$tmp/key" ]]; then
    echo "Empty wrapping key received on remote host" >&2
    exit 1
  fi
  tpm_sealdata -z -i "$tmp/key" -o "$tmp/key.sealed"
  base64 -w0 "$tmp/key.sealed"
' | tr -d '\r\n' | base64 -d > "$sealed"

if [[ ! -s "$sealed" || ! -s "$keys_jwe" ]]; then
  echo "Failed to produce sealed Tang key material for $machine" >&2
  exit 1
fi

clan vars set "$machine" tang/key.sealed < "$sealed"
clan vars set "$machine" tang/keys.jwe < "$keys_jwe"
clan vars fix "$machine"

echo "Stored tang/key.sealed and tang/keys.jwe for $machine"
