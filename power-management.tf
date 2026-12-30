# ============================================================
# POWER MANAGEMENT — the host runs 24/7
# ============================================================
# The nightly suspend (00:00) and shutdown (03:00) were removed: they overlapped
# the 03:00-04:30 backups, took Home Assistant down, and ran whenever Frigate
# could not be detected. Only Wake-on-LAN remains, for manual power-ups.
# ============================================================

locals {
  wol_link_hash = filebase64sha256("${path.module}/scripts/power/99-wol.link")
}

resource "null_resource" "deploy_wol_link" {
  triggers = {
    link_hash = local.wol_link_hash
  }

  provisioner "local-exec" {
    command = <<EOT
scp -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no ${path.module}/scripts/power/99-wol.link root@${var.proxmox_host_ip}:/etc/systemd/network/99-wol.link && \
ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${var.proxmox_host_ip} 'systemctl restart systemd-udevd'
EOT
  }
}

# Destroying a null_resource leaves its files on the host, so the old cron jobs,
# units and scripts are removed explicitly. Idempotent.
resource "null_resource" "remove_scheduled_power_off" {
  triggers = {
    version = "1"
  }

  provisioner "local-exec" {
    command = <<EOT
ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${var.proxmox_host_ip} 'bash -s' << 'REMOTE'
set -e
rm -f /etc/cron.d/homelab-scheduled-shutdown /etc/cron.d/homelab-scheduled-suspend
for unit in homelab-wake.timer homelab-wake.service disable-wakeup-devices.service; do
  if [ -f "/etc/systemd/system/$unit" ]; then
    systemctl disable --now "$unit"
    rm -f "/etc/systemd/system/$unit"
  fi
done
systemctl daemon-reload
rm -f /usr/local/bin/homelab-shutdown.sh /usr/local/bin/homelab-suspend.sh \
  /usr/local/bin/homelab-set-wake-alarm.sh /usr/local/bin/disable-wakeup-devices.sh
rtcwake -m disable || true
REMOTE
EOT
  }
}
