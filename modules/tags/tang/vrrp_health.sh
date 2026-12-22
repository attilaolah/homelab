#!/usr/bin/env bash

set -euo pipefail

systemctl is-active --quiet tangd.socket
systemctl is-active --quiet tcsd.service

if systemctl is-failed --quiet tang-unseal.service; then
  result="$(systemctl show -p Result --value tang-unseal.service)"
  code="$(systemctl show -p ExecMainCode --value tang-unseal.service)"
  status="$(systemctl show -p ExecMainStatus --value tang-unseal.service)"
  # Only ignore start-limit-hit when the last executed unseal exited cleanly (CLD_EXITED=1, status=0).
  [[ "$result" == "start-limit-hit" && "$code" == "1" && "$status" == "0" ]]
fi
