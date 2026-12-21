#!/usr/bin/env bash

set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "Usage: boot-ram-installer <machine>" >&2
  exit 2
fi

machine=$1
ip=$(jq -er --arg m "$machine" '.[$m]' "@machinesJson@" 2>/dev/null) || {
  echo "Unknown machine: $machine" >&2
  exit 2
}

ram_installer="@ramInstaller@"
needed_kb=$(du -skL "$ram_installer/bzImage" "$ram_installer/initrd" | awk '{s += $1} END {print s + 10240}')
avail_kb=$(ssh -T "root@$ip" "rm -rf /boot/ram-installer && df -Pk /boot | awk 'NR == 2 {print \$4}'" | tr -d '\r')

if [[ -z $avail_kb || $avail_kb -lt $needed_kb ]]; then
  echo "Insufficient free space on $machine:/boot (need ${needed_kb}K, have ${avail_kb:-0}K)" >&2
  exit 1
fi

echo "Uploading RAM installer (~$((needed_kb / 1024)) MiB) to $machine ($ip)..."
tar -C "$ram_installer" -chf - bzImage initrd |
  ssh -T "root@$ip" "mkdir -p /boot/ram-installer && tar -C /boot/ram-installer -xf -"

grub_entry=$(<"$ram_installer/grub-entry.cfg")
printf '%s\n' "$grub_entry" |
  ssh -T "root@$ip" "sed -i '/^# BEGIN ram-installer\$/,/^# END ram-installer\$/d' /boot/grub/grub.cfg && cat >> /boot/grub/grub.cfg"

work=$(mktemp -d "/tmp/boot-ram-installer-$machine.XXXXXX")
cleanup() {
  rm -rf "$work"
}
trap cleanup EXIT

grub-editenv "$work/grubenv" create
grub-editenv "$work/grubenv" set 'next_entry=NixOS RAM Installer'
ssh -T "root@$ip" "cat > /boot/grub/grubenv" < "$work/grubenv"

echo "Scheduled one-shot GRUB boot into 'NixOS RAM Installer'; rebooting $machine..."
# OpenSSH exits 255 when the remote host closes the connection during reboot.
rc=0
ssh -T "root@$ip" "systemctl reboot" || rc=$?
if [[ $rc -ne 0 && $rc -ne 255 ]]; then
  echo "Failed to trigger reboot on $machine (ssh exit code $rc)" >&2
  exit "$rc"
fi

# Only one machine is reimaged at a time on the trusted LAN, so checking the
# RAM installer hostname on the expected IP is sufficient before installing.
echo
echo "Once $machine boots into RAM (~20-30s), verify with:"
echo "  ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null root@$ip hostname"
echo "Then install skipping kexec:"
echo "  clan machines install $machine --phases disko,install,reboot --build-on local"
