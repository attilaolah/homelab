#!/usr/bin/env bash

set -euo pipefail

has_explicit_auth=0
for arg in "$@"; do
  case "$arg" in
    --)
      break
      ;;
    --user | --user=* | --password | --password=* | --auth-jwt-token | --auth-jwt-token=*)
      has_explicit_auth=1
      break
      ;;
  esac
done

if [[ "$has_explicit_auth" -eq 0 && -z "${ETCDCTL_USER+x}" && -z "${ETCDCTL_AUTH_JWT_TOKEN+x}" && -r "@etcdRootPasswordFile@" ]]; then
  ETCDCTL_USER="root:$(<"@etcdRootPasswordFile@")"
  export ETCDCTL_USER
fi

exec "@etcdBin@/etcdctl" "$@"
