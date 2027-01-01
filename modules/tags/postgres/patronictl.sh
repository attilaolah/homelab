#!/usr/bin/env bash

set -euo pipefail

if [[ -r "@restApiPasswordFile@" ]]; then
  PATRONI_CTL_USERNAME="@restApiUser@"
  PATRONI_CTL_PASSWORD="$(<"@restApiPasswordFile@")"
  export PATRONI_CTL_USERNAME PATRONI_CTL_PASSWORD
fi

exec "@patroniBin@/patronictl" "$@"
