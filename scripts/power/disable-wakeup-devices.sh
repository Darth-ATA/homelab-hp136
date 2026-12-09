#!/usr/bin/env bash
# disable-wakeup-devices.sh — Disable ACPI wakeup devices to prevent unwanted wakeups
# Deployed via Terraform to /usr/local/bin/disable-wakeup-devices.sh
# Runs as a systemd oneshot service on every boot.
#
# The mini PC was not staying suspended overnight because the USB dongle
# (Zigbee) and other PCIe devices had wakeup enabled in /proc/acpi/wakeup.
# Disabling them keeps the host in S3 suspend until the RTC wake alarm fires.

set -euo pipefail

for dev in \
  /sys/bus/pci/devices/0000:00:14.0/power/wakeup \
  /sys/bus/pci/devices/0000:00:1c.0/power/wakeup \
  /sys/bus/pci/devices/0000:00:1d.0/power/wakeup \
  /sys/devices/platform/ACPI000E:00/power/wakeup; do
  if [ -f "$dev" ]; then
    echo "disabled" > "$dev"
  fi
done