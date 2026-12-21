#!/usr/bin/env bash

set -euo pipefail

runtime_dir="@runtimeDir@"
lock_file="/run/tang.lock"

exec 9>"$lock_file"
flock 9

rm -f "$runtime_dir/sig.jwk" "$runtime_dir/exc.jwk"
