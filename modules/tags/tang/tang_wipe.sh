#!/usr/bin/env bash

set -euo pipefail

runtime_dir="@runtimeDir@"
lock_file="/run/tang.lock"

exec 9>"$lock_file"
flock 9

if [[ -n "$(systemctl list-units --state=active,activating --no-legend 'tangd@*')" ]]; then
  systemctl restart tang-wipe.timer
  exit 0
fi

rm -f "$runtime_dir/sig.jwk" "$runtime_dir/exc.jwk"
