#!/usr/bin/env bash
case "${*: -1}" in
  /proc/sys/kernel/random/boot_id) echo old ;;
  'systemctl reboot') : ;;
  'test -d /run/systemd/system && cat /proc/sys/kernel/random/boot_id')
    if [[ ${FAKE_BOOT_STALL:-0} == 1 ]]; then sleep 5; fi
    echo new
    ;;
  'systemctl is-system-running --wait')
    case "${FAKE_HEALTH:-running}" in
      stall) sleep 5 ;;
      degraded) echo degraded; exit 1 ;;
      *) echo running ;;
    esac
    ;;
  'systemctl --failed --no-pager') echo failed-units ;;
  *) exit 2 ;;
esac
