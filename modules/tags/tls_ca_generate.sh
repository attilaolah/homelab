#!/usr/bin/env bash

set -euo pipefail

: "${out:?}"

openssl genpkey -algorithm ML-DSA-65 -out "$out/@keyFile@"

openssl req -x509 -new \
  -key "$out/@keyFile@" \
  -days 3650 \
  -subj "/CN=TLS CA: @domain@" \
  -addext "basicConstraints=critical,CA:TRUE,pathlen:1" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" \
  -addext "subjectKeyIdentifier=hash" \
  -out "$out/@certificateFile@"
