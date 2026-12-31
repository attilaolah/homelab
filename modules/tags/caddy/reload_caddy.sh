#!/usr/bin/env bash

set -euo pipefail

state="$(systemctl is-active caddy.service || true)"
case "$state" in
  active | reloading)
    exec systemctl --no-block reload-or-restart caddy.service
    ;;
  failed)
    systemctl reset-failed caddy.service keepalived.service || true
    exec systemctl --no-block start caddy.service keepalived.service
    ;;
esac
