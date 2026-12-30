# ZFS Dataset Tuning
# Manages ZFS dataset properties that are not exposed via the Proxmox API.
# Uses null_resource + local-exec to apply settings via SSH on the Proxmox host.

locals {
  # Media dataset — shared bind mount between LXC 101 (docker) and LXC 105 (jellyfin)
  # Stores videos, torrents, and other large media files
  media_dataset            = "rpool/data/media"
  media_dataset_recordsize = "1M"
  media_dataset_atime      = "off"

  # Torrents dataset — qBittorrent downloads on dedicated ZFS dataset
  torrents_dataset            = "rpool/data/torrents"
  torrents_dataset_recordsize = "1M"
  torrents_dataset_atime      = "off"

  # Soulseek dataset — slskd downloads on dedicated ZFS dataset
  soulseek_dataset            = "rpool/data/soulseek"
  soulseek_dataset_recordsize = "1M"
  soulseek_dataset_atime      = "off"

  # Shared dataset — Samba share for file exchange between homelab and clients (Mac/PC)
  shared_dataset            = "rpool/data/shared"
  shared_dataset_recordsize = "1M"
  shared_dataset_atime      = "off"
}

# Apply ZFS tuning for the media dataset
# recordsize=1M: Large files (videos, torrents) benefit from 1M block size — less fragmentation,
#   better compression ratios, and improved sequential read throughput.
# atime=off: No need to track file access times on media storage — saves writes and metadata overhead.
resource "null_resource" "zfs_dataset_media_tuning" {
  triggers = {
    dataset    = local.media_dataset
    recordsize = local.media_dataset_recordsize
    atime      = local.media_dataset_atime
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'zfs set recordsize=${local.media_dataset_recordsize} ${local.media_dataset} && zfs set atime=${local.media_dataset_atime} ${local.media_dataset}'"
  }
}

# Apply ZFS tuning for the torrents dataset
# recordsize=1M: Large files (videos, torrents) benefit from 1M block size
# atime=off: No need to track file access times on torrent storage
resource "null_resource" "zfs_dataset_torrents_tuning" {
  triggers = {
    dataset    = local.torrents_dataset
    recordsize = local.torrents_dataset_recordsize
    atime      = local.torrents_dataset_atime
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'zfs set recordsize=${local.torrents_dataset_recordsize} ${local.torrents_dataset} && zfs set atime=${local.torrents_dataset_atime} ${local.torrents_dataset}'"
  }
}

# Apply ZFS tuning for the soulseek dataset
# recordsize=1M: Large files (videos, torrents) benefit from 1M block size
# atime=off: No need to track file access times on soulseek storage
resource "null_resource" "zfs_dataset_soulseek_tuning" {
  triggers = {
    dataset    = local.soulseek_dataset
    recordsize = local.soulseek_dataset_recordsize
    atime      = local.soulseek_dataset_atime
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'zfs set recordsize=${local.soulseek_dataset_recordsize} ${local.soulseek_dataset} && zfs set atime=${local.soulseek_dataset_atime} ${local.soulseek_dataset}'"
  }
}

# Create the shared dataset (if missing) and apply ZFS tuning
# Idempotent: skips creation if the dataset already exists
resource "null_resource" "zfs_dataset_shared_create" {
  triggers = {
    dataset = local.shared_dataset
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'zfs list ${local.shared_dataset} >/dev/null 2>&1 || zfs create ${local.shared_dataset}'"
  }
}

resource "null_resource" "zfs_dataset_shared_tuning" {
  depends_on = [null_resource.zfs_dataset_shared_create]

  triggers = {
    dataset    = local.shared_dataset
    recordsize = local.shared_dataset_recordsize
    atime      = local.shared_dataset_atime
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'zfs set recordsize=${local.shared_dataset_recordsize} ${local.shared_dataset} && zfs set atime=${local.shared_dataset_atime} ${local.shared_dataset}'"
  }
}

# Set ownership of the shared dataset mountpoint to UID/GID 1000 (media user),
# consistent with the other data datasets, so Samba/container writes work.
resource "null_resource" "zfs_dataset_shared_ownership" {
  depends_on = [null_resource.zfs_dataset_shared_create]

  triggers = {
    dataset = local.shared_dataset
    owner   = "1000:1000"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'chown 1000:1000 /${local.shared_dataset} && chmod 777 /${local.shared_dataset}'"
  }
}

# Weekly TRIM of the pool SSD. On 2026-12-30 the never-trimmed drive made writes wait 2-3 s
# and blocked txg_sync for over 2 minutes; see docs/troubleshooting.md, section 9.
# Rate limited so guests stay responsive. Sunday 08:00 avoids the backup window (03:00-04:30)
# and the scheduled overnight suspend (00:00-07:00).
resource "null_resource" "zfs_weekly_trim_cron" {
  triggers = {
    pool      = "rpool"
    cron_spec = "0 8 * * 0 zpool trim -r 200M"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'echo \"0 8 * * 0 root /usr/sbin/zpool trim -r 200M rpool\" > /etc/cron.d/zfs-weekly-trim && chmod 644 /etc/cron.d/zfs-weekly-trim'"
  }
}
