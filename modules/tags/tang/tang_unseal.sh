#!/usr/bin/env bash

set -euo pipefail

runtime_dir="@runtimeDir@"
lock_file="/run/tang.lock"

exec 9>"$lock_file"
flock 9

if [[ ! -s "$runtime_dir/sig.jwk" || ! -s "$runtime_dir/exc.jwk" ]]; then
  tmp="$(mktemp -d /run/tang-unseal.XXXXXX)"
  cleanup() {
    rm -rf "$tmp"
  }
  trap cleanup EXIT

  wrap_key="$(tpm_unsealdata -z -i "@keySealed@" | tr -d '\r\n')"
  if [[ -z "$wrap_key" ]]; then
    echo "Failed to unseal Tang wrapping key from TPM" >&2
    exit 1
  fi

  printf '{"kty":"oct","k":"%s"}\n' "$wrap_key" |
    jose jwe dec -i "@keysJwe@" -k - |
    tar -C "$tmp" -xf -

  for key_file in sig.jwk exc.jwk; do
    if [[ ! -s "$tmp/$key_file" ]]; then
      echo "Missing $key_file in decrypted Tang bundle" >&2
      exit 1
    fi
    chown root:tang "$tmp/$key_file"
    chmod 0440 "$tmp/$key_file"
    mv -f "$tmp/$key_file" "$runtime_dir/$key_file"
  done
fi

systemctl restart tang-wipe.timer
