#!/usr/bin/env bash

set -euo pipefail

if [[ -r "@restApiPasswordFile@" ]]; then
  PATRONI_CTL_USERNAME="@restApiUser@"
  PATRONI_CTL_PASSWORD="$(<"@restApiPasswordFile@")"
  export PATRONI_CTL_USERNAME PATRONI_CTL_PASSWORD
fi

if [[ -r "@etcdPatroniPasswordFile@" ]]; then
  PATRONI_ETCD3_PROTOCOL="https"
  PATRONI_ETCD3_USERNAME="@etcdPatroniUser@"
  PATRONI_ETCD3_PASSWORD="$(<"@etcdPatroniPasswordFile@")"
  export PATRONI_ETCD3_PROTOCOL PATRONI_ETCD3_USERNAME PATRONI_ETCD3_PASSWORD
fi

exec "@patroniBin@/patronictl" "$@"
