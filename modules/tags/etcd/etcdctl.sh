#!/usr/bin/env bash

set -euo pipefail

if [[ -z "${ETCDCTL_USER+x}" && -r "@etcdRootPasswordFile@" ]]; then
  ETCDCTL_USER="root:$(<"@etcdRootPasswordFile@")"
  export ETCDCTL_USER
fi

exec "@etcdBin@/etcdctl" "$@"
