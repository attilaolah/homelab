#!/usr/bin/env bash

set -euo pipefail

systemctl is-active --quiet tangd.socket
systemctl is-active --quiet tcsd.service

if systemctl is-failed --quiet tang-unseal.service; then
  result="$(systemctl show -p Result --value tang-unseal.service)"
  [[ "$result" == "start-limit-hit" ]]
fi
