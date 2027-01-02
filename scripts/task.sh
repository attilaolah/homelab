#!/usr/bin/env bash

set -euo pipefail

# Interpret trailing arguments as hosts only for the simple update form.
if [[ $# -ge 2 && ( $1 == update || $1 == update:reboot ) && $2 != -* ]]; then
  update_task=$1
  shift
  for host in "$@"; do
    if [[ ! "$host" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*$ ]]; then
      echo "Invalid machine name: $host" >&2
      exit 2
    fi
  done
  exec @task@ "$update_task" -- "$@"
fi

exec @task@ "$@"
