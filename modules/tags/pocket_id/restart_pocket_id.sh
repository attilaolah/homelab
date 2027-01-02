#!/usr/bin/env bash

set -euo pipefail

state="$(systemctl is-active pocket-id.service || true)"
case "$state" in
  active | reloading | activating)
    exec systemctl --no-block restart pocket-id.service
    ;;
  failed | inactive)
    systemctl reset-failed pocket-id.service
    exec systemctl --no-block start pocket-id.service
    ;;
  *) : ;; # Leave other states unchanged.
esac
