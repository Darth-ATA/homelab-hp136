# ============================================================
# CLEANUP AUTOMATION — Space management via Terraform
# ============================================================
# Pattern: Deploy scripts from scripts/cleanup/ then install cron
# All cleanup runs on Proxmox host or inside LXC containers
# ============================================================

# ----------------------------------------------------------------------
# BACKUP CLEANUP — Deploy improved script (replaces existing in monitoring.tf)
# ----------------------------------------------------------------------

resource "null_resource" "deploy_backup_cleanup_script" {
  triggers = {
    script_version = "v2-7daily-6monthly"
  }

  provisioner "local-exec" {
    command = "scp -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no scripts/cleanup/cleanup-backups.sh root@${local.host_ip}:/usr/local/bin/cleanup-backups.sh && ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'chmod +x /usr/local/bin/cleanup-backups.sh'"
  }
}

# The backup cleanup cron already exists in monitoring.tf (runs at 01:00 and 05:00)
# It will automatically use the new script deployed above.

# ----------------------------------------------------------------------
# TORRENT CLEANUP — Deluge seeding management
# ----------------------------------------------------------------------

resource "null_resource" "deploy_torrent_cleanup_script" {
  triggers = {
    script_version = "v1-ratio2-age30-size10"
  }

  provisioner "local-exec" {
    command = "scp -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no scripts/cleanup/cleanup-torrents.sh root@${local.host_ip}:/usr/local/bin/cleanup-torrents.sh && ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'chmod +x /usr/local/bin/cleanup-torrents.sh'"
  }
}

resource "null_resource" "torrent_cleanup_cron" {
  triggers = {
    container_id = 101
    cron_spec    = "torrent cleanup daily at 02:00"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 101 -- sh -c \"echo \\\"0 2 * * * root /usr/local/bin/cleanup-torrents.sh\\\" > /etc/cron.d/torrent-cleanup && chmod 644 /etc/cron.d/torrent-cleanup\"'"
  }
}

# ----------------------------------------------------------------------
# SOULSEEK CLEANUP — slskd downloads & failed_imports
# ----------------------------------------------------------------------

resource "null_resource" "deploy_soulseek_cleanup_script" {
  triggers = {
    script_version = "v1-incomplete7-failed14"
  }

  provisioner "local-exec" {
    command = "scp -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no scripts/cleanup/cleanup-soulseek.sh root@${local.host_ip}:/usr/local/bin/cleanup-soulseek.sh && ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'chmod +x /usr/local/bin/cleanup-soulseek.sh'"
  }
}

resource "null_resource" "soulseek_cleanup_cron" {
  triggers = {
    container_id = 101
    cron_spec    = "soulseek cleanup daily at 03:00"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 101 -- sh -c \"echo \\\"0 3 * * * root /usr/local/bin/cleanup-soulseek.sh\\\" > /etc/cron.d/soulseek-cleanup && chmod 644 /etc/cron.d/soulseek-cleanup\"'"
  }
}

# ----------------------------------------------------------------------
# DOCKER VOLUME PRUNE — Additional safety
# ----------------------------------------------------------------------

resource "null_resource" "docker_volume_prune_cron" {
  triggers = {
    container_id = 101
    cron_spec    = "docker volume prune monthly"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 101 -- sh -c \"echo \\\"0 4 1 * * root docker volume prune -f --filter label!=keep\\\" > /etc/cron.d/docker-volume-prune && chmod 644 /etc/cron.d/docker-volume-prune\"'"
  }
}

# ----------------------------------------------------------------------
# JELLYFIN CACHE CLEANUP — Transcode cache & metadata
# ----------------------------------------------------------------------

resource "null_resource" "deploy_jellyfin_cleanup_script" {
  triggers = {
    script_version = "v1-cache3-metadata30"
  }

  provisioner "local-exec" {
    command = "scp -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no scripts/cleanup/cleanup-jellyfin.sh root@${local.host_ip}:/usr/local/bin/cleanup-jellyfin.sh && ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'chmod +x /usr/local/bin/cleanup-jellyfin.sh'"
  }
}

resource "null_resource" "jellyfin_cache_cleanup_cron" {
  triggers = {
    container_id = 105
    cron_spec    = "jellyfin cache cleanup weekly Sunday 04:00"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 105 -- sh -c \"echo \\\"0 4 * * 0 root /usr/local/bin/cleanup-jellyfin.sh\\\" > /etc/cron.d/jellyfin-cleanup && chmod 644 /etc/cron.d/jellyfin-cleanup\"'"
  }
}

# ----------------------------------------------------------------------
# ZFS SNAPSHOT PRUNING — Media dataset auto-snapshot cleanup
# Keeps last 7 daily, 4 weekly, 3 monthly
# ----------------------------------------------------------------------

resource "null_resource" "deploy_zfs_snapshot_prune_script" {
  triggers = {
    script_version = "v1-daily7-weekly4-monthly3"
  }

  provisioner "local-exec" {
    command = "scp -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no scripts/cleanup/cleanup-zfs-snapshots.sh root@${local.host_ip}:/usr/local/bin/cleanup-zfs-snapshots.sh && ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'chmod +x /usr/local/bin/cleanup-zfs-snapshots.sh'"
  }
}

resource "null_resource" "zfs_snapshot_prune_cron" {
  triggers = {
    cron_spec = "zfs snapshot prune monthly 1st 05:00"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'sh -c \"echo \\\"0 5 1 * * root /usr/local/bin/cleanup-zfs-snapshots.sh\\\" > /etc/cron.d/zfs-snapshot-prune && chmod 644 /etc/cron.d/zfs-snapshot-prune\"'"
  }
}

# ----------------------------------------------------------------------
# DELUGE GHOST SPACE RECOVERY — Restart deluge if deleted-but-open files found
# Prevents 11G+ space leak from deleted torrents held open by deluge process
# ----------------------------------------------------------------------

resource "null_resource" "deploy_deluge_ghost_cleanup_script" {
  triggers = {
    script_version = "v1-weekly-check"
  }

  provisioner "local-exec" {
    command = "scp -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no scripts/cleanup/cleanup-deluge-ghost.sh root@${local.host_ip}:/usr/local/bin/cleanup-deluge-ghost.sh && ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'chmod +x /usr/local/bin/cleanup-deluge-ghost.sh'"
  }
}

resource "null_resource" "deluge_ghost_cleanup_cron" {
  triggers = {
    cron_spec = "deluge ghost space check weekly Sunday 06:00"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'sh -c \"echo \\\"0 6 * * 0 root /usr/local/bin/cleanup-deluge-ghost.sh\\\" > /etc/cron.d/deluge-ghost-cleanup && chmod 644 /etc/cron.d/deluge-ghost-cleanup\"'"
  }
}

# ----------------------------------------------------------------------
# ZFS DISK ALERT — Telegram notification when pool usage >= 80%
# ----------------------------------------------------------------------

resource "null_resource" "deploy_zfs_disk_check_script" {
  triggers = {
    script_version = "v1-daily-top5"
  }

  provisioner "local-exec" {
    command = "scp -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no scripts/check-zfs-disk.sh root@${local.host_ip}:/usr/local/bin/check-zfs-disk.sh && ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'chmod +x /usr/local/bin/check-zfs-disk.sh'"
  }
}

resource "null_resource" "zfs_disk_check_cron" {
  triggers = {
    cron_spec = "zfs disk check daily at 09:00 threshold 80%"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'sh -c \"echo \\\"0 9 * * * root /usr/local/bin/check-zfs-disk.sh -t 80\\\" > /etc/cron.d/zfs-disk-check && chmod 644 /etc/cron.d/zfs-disk-check\"'"
  }
}

# Manual trigger
resource "null_resource" "zfs_disk_check_manual" {
  triggers = {
    manual_trigger = "run zfs disk check now"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} '/usr/local/bin/check-zfs-disk.sh -t 80'"
  }
}

# ----------------------------------------------------------------------
# MANUAL TRIGGERS — Run cleanup on demand via terraform apply -replace
# ----------------------------------------------------------------------

resource "null_resource" "backup_cleanup_manual" {
  triggers = {
    manual_trigger = "run backup cleanup now"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} '/usr/local/bin/cleanup-backups.sh'"
  }
}

resource "null_resource" "torrent_cleanup_manual" {
  triggers = {
    manual_trigger = "run torrent cleanup now"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 101 -- /usr/local/bin/cleanup-torrents.sh'"
  }
}

resource "null_resource" "soulseek_cleanup_manual" {
  triggers = {
    manual_trigger = "run soulseek cleanup now"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 101 -- /usr/local/bin/cleanup-soulseek.sh'"
  }
}

resource "null_resource" "jellyfin_cleanup_manual" {
  triggers = {
    manual_trigger = "run jellyfin cleanup now"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 105 -- /usr/local/bin/cleanup-jellyfin.sh'"
  }
}

resource "null_resource" "deluge_ghost_cleanup_manual" {
  triggers = {
    manual_trigger = "run deluge ghost space recovery now"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} '/usr/local/bin/cleanup-deluge-ghost.sh'"
  }
}

# ============================================================
# DOCKER PRUNE WEEKLY — CT 101 (images, containers, networks)
# ============================================================

resource "null_resource" "deploy_docker_prune_script" {
  triggers = {
    script_version = "v1-weekly-until168h"
  }

  provisioner "local-exec" {
    command = "scp -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no scripts/cleanup/cleanup-docker-prune.sh root@${local.host_ip}:/usr/local/bin/cleanup-docker-prune.sh && ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct push 101 /usr/local/bin/cleanup-docker-prune.sh /usr/local/bin/cleanup-docker-prune.sh && pct exec 101 -- chmod +x /usr/local/bin/cleanup-docker-prune.sh'"
  }
}

resource "null_resource" "docker_prune_weekly_cron" {
  triggers = {
    container_id = 101
    cron_spec    = "docker prune weekly Sunday 03:00"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 101 -- sh -c \"echo \\\"0 3 * * 0 root /usr/local/bin/cleanup-docker-prune.sh\\\" > /etc/cron.d/docker-prune-weekly && chmod 644 /etc/cron.d/docker-prune-weekly\"'"
  }
}

resource "null_resource" "docker_prune_weekly_manual" {
  triggers = {
    manual_trigger = "run docker prune now"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 101 -- /usr/local/bin/cleanup-docker-prune.sh'"
  }
}

# ============================================================
# DOCKER LOG ROTATION — CT 101 (daemon.json max-size/max-file)
# ============================================================

resource "null_resource" "deploy_docker_logs_script" {
  triggers = {
    script_version = "v1-maxsize10m-maxfile3"
  }

  provisioner "local-exec" {
    command = "scp -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no scripts/cleanup/cleanup-docker-logs.sh root@${local.host_ip}:/usr/local/bin/cleanup-docker-logs.sh && ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct push 101 /usr/local/bin/cleanup-docker-logs.sh /usr/local/bin/cleanup-docker-logs.sh && pct exec 101 -- chmod +x /usr/local/bin/cleanup-docker-logs.sh'"
  }
}

resource "null_resource" "docker_logs_apply" {
  triggers = {
    container_id = 101
    config_hash  = "daemon-json-max-size-10m-max-file-3"
  }
  depends_on = [null_resource.deploy_docker_logs_script]

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 101 -- /usr/local/bin/cleanup-docker-logs.sh'"
  }
}

resource "null_resource" "docker_logs_manual" {
  triggers = {
    manual_trigger = "apply docker log rotation now"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 101 -- /usr/local/bin/cleanup-docker-logs.sh'"
  }
}

# ============================================================
# APT CLEANUP WEEKLY — CT 101
# ============================================================

resource "null_resource" "deploy_apt_cleanup_script" {
  triggers = {
    script_version = "v1-weekly-apt-clean"
  }

  provisioner "local-exec" {
    command = "scp -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no scripts/cleanup/cleanup-apt.sh root@${local.host_ip}:/usr/local/bin/cleanup-apt.sh && ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct push 101 /usr/local/bin/cleanup-apt.sh /usr/local/bin/cleanup-apt.sh && pct exec 101 -- chmod +x /usr/local/bin/cleanup-apt.sh'"
  }
}

resource "null_resource" "apt_cleanup_cron" {
  triggers = {
    container_id = 101
    cron_spec    = "apt cleanup weekly Monday 04:00"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 101 -- sh -c \"echo \\\"0 4 * * 1 root /usr/local/bin/cleanup-apt.sh\\\" > /etc/cron.d/apt-cleanup-weekly && chmod 644 /etc/cron.d/apt-cleanup-weekly\"'"
  }
}

resource "null_resource" "apt_cleanup_manual" {
  triggers = {
    manual_trigger = "run apt cleanup now"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 101 -- /usr/local/bin/cleanup-apt.sh'"
  }
}

# ============================================================
# JOURNAL VACUUM MONTHLY — CT 101
# ============================================================

resource "null_resource" "deploy_journal_vacuum_script" {
  triggers = {
    script_version = "v1-monthly-vacuum7d"
  }

  provisioner "local-exec" {
    command = "scp -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no scripts/cleanup/cleanup-journal.sh root@${local.host_ip}:/usr/local/bin/cleanup-journal.sh && ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct push 101 /usr/local/bin/cleanup-journal.sh /usr/local/bin/cleanup-journal.sh && pct exec 101 -- chmod +x /usr/local/bin/cleanup-journal.sh'"
  }
}

resource "null_resource" "journal_vacuum_cron" {
  triggers = {
    container_id = 101
    cron_spec    = "journal vacuum monthly 1st 05:00"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 101 -- sh -c \"echo \\\"0 5 1 * * root /usr/local/bin/cleanup-journal.sh\\\" > /etc/cron.d/journal-vacuum-monthly && chmod 644 /etc/cron.d/journal-vacuum-monthly\"'"
  }
}

resource "null_resource" "journal_vacuum_manual" {
  triggers = {
    manual_trigger = "run journal vacuum now"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 101 -- /usr/local/bin/cleanup-journal.sh'"
  }
}

# ============================================================
# OLD BACKUP RETENTION WEEKLY — Host (keep last 3 per VM/CT)
# ============================================================

resource "null_resource" "deploy_backup_retention_script" {
  triggers = {
    script_version = "v1-weekly-keep3"
  }

  provisioner "local-exec" {
    command = "scp -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no scripts/cleanup/cleanup-backups-old.sh root@${local.host_ip}:/usr/local/bin/cleanup-backups-old.sh && ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'chmod +x /usr/local/bin/cleanup-backups-old.sh'"
  }
}

resource "null_resource" "backup_retention_cron" {
  triggers = {
    cron_spec = "backup retention weekly Saturday 06:00"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'sh -c \"echo \\\"0 6 * * 6 root /usr/local/bin/cleanup-backups-old.sh\\\" > /etc/cron.d/backup-retention-weekly && chmod 644 /etc/cron.d/backup-retention-weekly\"'"
  }
}

resource "null_resource" "backup_retention_manual" {
  triggers = {
    manual_trigger = "run backup retention now"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} '/usr/local/bin/cleanup-backups-old.sh'"
  }
}