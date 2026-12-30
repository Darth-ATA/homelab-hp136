# Backup Job Configurations
# All backups use 'local' (dir-type storage) which supports backup content type
# DO NOT use 'local-zfs' (ZFS pool) for backups - it does NOT support backup content type
# Schedules use systemd calendar format: https://www.freedesktop.org/software/systemd/man/systemd.time.html#Calendar%20Event

# Home Assistant VM (100) - Daily 21:00
# Commented out - backup job needs to be recreated
resource "proxmox_backup_job" "home_assistant" {
  id       = "home-assistant-backup"
  schedule = "*-*-* 21:00"
  storage  = "local"
  vmid     = ["100"]
  mode     = "snapshot"
  compress = "zstd"
  enabled  = true

  mailnotification = "failure"

  # Keep last 3 backups (reduced from 5 to stay within 23G local storage)
  prune_backups = {
    keep-last = "3"
  }
}

# Docker container (101) - Daily 03:00 (off-peak, no contention)
# Re-import when ready: terraform import proxmox_backup_job.docker prxhp136/docker-backup
# exclude-path fix available in bpg/proxmox >= 0.119.0
resource "proxmox_backup_job" "docker" {
  id       = "docker-backup"
  schedule = "*-*-* 03:00"
  storage  = "local"
  vmid     = ["101"]
  mode     = "snapshot"
  compress = "zstd"
  enabled  = true

  mailnotification = "failure"

  # Only the Frigate recordings: DARTH-GAIN keeps users.db and user_* directly in
  # /data. media, torrents, soulseek and shared are bind mounts, which vzdump
  # never includes.
  exclude_path = ["/data/frigate"]

  # Daily + Last of each month
  prune_backups = {
    keep-daily   = "1"
    keep-monthly = "1"
  }
}

# Tailscale container (102) - Daily 03:45 (after CT 101)
resource "proxmox_backup_job" "tailscale" {
  id       = "tailscale-backup"
  schedule = "*-*-* 03:45"
  storage  = "local"
  vmid     = ["102"]
  mode     = "snapshot"
  compress = "zstd"
  enabled  = true

  mailnotification = "failure"

  # Daily + Last of each month
  prune_backups = {
    keep-daily   = "1"
    keep-monthly = "1"
  }
}

# AdGuard container (103) - Daily 04:00 (after CT 102)
resource "proxmox_backup_job" "adguard" {
  id       = "adguard-backup"
  schedule = "*-*-* 04:00"
  storage  = "local"
  vmid     = ["103"]
  mode     = "snapshot"
  compress = "zstd"
  enabled  = true

  mailnotification = "failure"

  # Daily + Last of each month
  prune_backups = {
    keep-daily   = "1"
    keep-monthly = "1"
  }
}

# Vaultwarden container (104) - Daily 04:15 (after CT 103)
resource "proxmox_backup_job" "vaultwarden" {
  id       = "vaultwarden-backup"
  schedule = "*-*-* 04:15"
  storage  = "local"
  vmid     = ["104"]
  mode     = "snapshot"
  compress = "zstd"
  enabled  = true

  mailnotification = "failure"

  # Daily + Last of each month
  prune_backups = {
    keep-daily   = "1"
    keep-monthly = "1"
  }
}

# Jellyfin container (105) - Daily 04:30 (after CT 104)
# NOTE: Import after creating LXC 105:
#   terraform import proxmox_backup_job.jellyfin prxhp136/jellyfin-backup
resource "proxmox_backup_job" "jellyfin" {
  id       = "jellyfin-backup"
  schedule = "*-*-* 04:30"
  storage  = "local"
  vmid     = ["105"]
  mode     = "snapshot"
  compress = "zstd"
  enabled  = true

  mailnotification = "failure"

  # Daily + Last of each month
  prune_backups = {
    keep-daily   = "1"
    keep-monthly = "1"
  }
}
