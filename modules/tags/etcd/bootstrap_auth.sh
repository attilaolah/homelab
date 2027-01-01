#!/usr/bin/env bash

set -euo pipefail

etcdctl="@etcdBin@/etcdctl"
root_pw="$(<"@etcdRootPasswordFile@")"
patroni_pw="$(<"@etcdPatroniPasswordFile@")"

export ETCDCTL_ENDPOINTS="@etcdEndpoints@"
export ETCDCTL_CACERT="@caFile@"
export ETCDCTL_CERT="@tlsCert@"
export ETCDCTL_KEY="@tlsKey@"

if ETCDCTL_USER="root:${root_pw}" "$etcdctl" auth status 2>/dev/null | grep -q "Authentication Status: true"; then
  export ETCDCTL_USER="root:${root_pw}"
  auth_enabled=1
else
  unset ETCDCTL_USER
  auth_enabled=0
fi

"$etcdctl" role get root >/dev/null 2>&1 || "$etcdctl" role add root
if "$etcdctl" user get root >/dev/null 2>&1; then
  printf '%s\n' "$root_pw" | "$etcdctl" user passwd --interactive=false root
else
  printf '%s\n' "$root_pw" | "$etcdctl" user add --interactive=false root
fi
"$etcdctl" user grant-role root root

"$etcdctl" role get "@etcdPatroniUser@" >/dev/null 2>&1 || "$etcdctl" role add "@etcdPatroniUser@"
"$etcdctl" role grant-permission "@etcdPatroniUser@" readwrite --prefix=true "@patroniPrefix@"
if "$etcdctl" user get "@etcdPatroniUser@" >/dev/null 2>&1; then
  printf '%s\n' "$patroni_pw" | "$etcdctl" user passwd --interactive=false "@etcdPatroniUser@"
else
  printf '%s\n' "$patroni_pw" | "$etcdctl" user add --interactive=false "@etcdPatroniUser@"
fi
"$etcdctl" user grant-role "@etcdPatroniUser@" "@etcdPatroniUser@"

if [[ "$auth_enabled" -eq 0 ]]; then
  "$etcdctl" auth enable
fi

ETCDCTL_USER="root:${root_pw}" "$etcdctl" auth status
