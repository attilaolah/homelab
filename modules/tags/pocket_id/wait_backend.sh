#!/usr/bin/env bash

set -euo pipefail

for _ in $(seq 1 120); do
  if nc -z 127.0.0.1 "@tlsPort@" >/dev/null 2>&1; then
    exit 0
  fi
  sleep 0.25
done

echo "Timed out waiting for Pocket ID TLS backend on @tlsAddress@" >&2
exit 1
