#!/usr/bin/env bash

set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: tpm-tls-sign <machine>" >&2
  exit 2
fi

machine=$1
ip="$(jq -er --arg m "$machine" '.[$m]' "@machinesJson@" 2>/dev/null)" || {
  echo "Unknown machine: $machine" >&2
  exit 2
}

umask 077
work="$(mktemp -d "/tmp/tpm-tls-sign-$machine.XXXXXX")"
root_key="$work/root-ca.key"
csr="$work/@tpmCaCsrFile@"
crt="$work/@tpmCaCertificateFile@"
key="$work/@tpmCaKeyFile@"
serial="$work/@tpmCaSerialFile@"

repo="${CLAN_DIR:-$(git rev-parse --show-toplevel)}"
root_crt="$repo/vars/shared/@clusterCaGenerator@/@clusterCaCertificateFile@/value"
if [[ ! -s "$root_crt" ]]; then
  echo "Missing root CA certificate: $root_crt" >&2
  echo "Generate it first with: clan vars generate $machine --generator @clusterCaGenerator@" >&2
  exit 1
fi

cleanup() {
  rm -rf "$work"
}
trap cleanup EXIT

ssh -T "root@$ip" cat "@tpmCaCsr@" > "$csr"
ssh -T "root@$ip" cat "@tpmCaKey@" > "$key"
if [[ ! -s "$csr" || ! -s "$key" ]]; then
  echo "Missing @tpmCaCsr@ or @tpmCaKey@ on $machine; run tpm-tls-bootstrap there first" >&2
  exit 1
fi

clan vars get "$machine" "@clusterCaGenerator@/@clusterCaKeyFile@" > "$root_key"
if [[ ! -s "$root_key" ]]; then
  echo "Failed to read cold root CA private key" >&2
  exit 1
fi

# Omit -sha256: ML-DSA-65 uses its own internal digest in OpenSSL 3.5+.
openssl x509 \
  -req \
  -in "$csr" \
  -CA "$root_crt" \
  -CAkey "$root_key" \
  -CAserial "$serial" \
  -CAcreateserial \
  -out "$crt" \
  -days 365 \
  -extfile "@intermediateCaExt@"

openssl verify -CAfile "$root_crt" "$crt"

clan vars set "$machine" "@tpmGenerator@/@tpmCaKeyFile@" < "$key"
clan vars set "$machine" "@tpmGenerator@/@tpmCaCertificateFile@" < "$crt"
clan vars fix "$machine"

echo "Stored @tpmGenerator@/@tpmCaKeyFile@ and @tpmGenerator@/@tpmCaCertificateFile@ for $machine"
