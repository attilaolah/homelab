#!/usr/bin/env bash

set -euo pipefail

if [[ ! -s "@tlsCert@" || ! -s "@tlsKey@" ]] ||
  ! openssl x509 -checkend 0 -noout -in "@tlsCert@" >/dev/null 2>&1; then
  exec systemctl start issue-tls-certificate.service
fi
