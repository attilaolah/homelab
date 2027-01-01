#!/usr/bin/env bash
printf '%s\n' "$*" >>"$FAKE_PING_LOG"
[[ $3 != "${FAKE_PING_FAIL_IP:-}" ]]
