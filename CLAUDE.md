# CLAUDE.md - Project Context for AI Agents

## Quick Start - Connecting to Proxmox

**Proxmox Host:** 10.10.10.134
**SSH User:** root
**SSH Key:** ~/.ssh/homelab_key
**Web UI:** https://10.10.10.134:8006

### Basic SSH Connection
```bash
ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@10.10.10.134
```

### Running Commands Remotely
```bash
ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@10.10.10.134 "pct list"
ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@10.10.10.134 "qm list"
```

### Accessing Containers (LXC)
```bash
# Exec command inside container
ssh -i ~/.ssh/homelab_key root@10.10.10.134 "pct exec 101 -- docker ps"

# Shell inside container
ssh -i ~/.ssh/homelab_key root@10.10.10.134 "pct enter 101"
```

### Accessing VMs
```bash
# Shell inside VM
ssh -i ~/.ssh/homelab_key root@10.10.10.134 "qm terminal 100"

# Exit qemu terminal: Ctrl-]
```

## Container/VM IDs

| ID | Name | Type | IP | Specs |
|----|------|------|-----|-------|
| 100 | home_assistant | VM | 10.10.10.100 | 2 cores, 4GB RAM, 32GB disk |
| 101 | docker | LXC | 10.10.10.142 | 2 cores, 6GB RAM, **150GB** disk, iGPU passthrough |
| 102 | tailscale | LXC | 10.10.10.102 | 1 core, 512MB RAM, 2GB disk |
| 103 | adguard | LXC | 10.10.10.2 | 1 core, 512MB RAM, 2GB disk |
| 104 | vaultwarden | LXC | 10.10.10.144 | 1 core, 512MB RAM, 4GB disk |
| 105 | jellyfin | LXC | 10.10.10.145 | 2 cores, 4GB RAM, **16GB** disk, iGPU passthrough |

## Terraform

- **API Endpoint:** https://10.10.10.134:8006/api2/json
- **API Token:** In terraform.tfvars (NOT committed to git)
- **Provider:** bpg/proxmox

Run terraform commands in the project root:
```bash
cd /Users/alejandrotorresaguilera/homelab-terraform
terraform plan
terraform apply
```

## Key Files

- `.claude/rules.md` - AI agent rules and best practices
- `README.md` - Full project documentation
- `NETWORK.md` - Network configuration details (IPs, MACs, services, Frigate)
- `RECOVERY.md` - Disaster recovery and backup restore procedures
- `docker/README.md` - Docker services documentation (Arcane-managed stack)
- `docs/download-pipeline-troubleshooting.md` - Sonarr/Prowlarr/qBittorrent fix guide
- `docs/bluetooth-ceiling-fan-setup.md` - FanLamp Pro BLE setup guide
- `scripts/` - Utility scripts (deploy, backup, monitoring)

## Core Principles

### Terraform-First Infrastructure

**ALL infrastructure and operational configuration MUST be managed via Terraform whenever possible.** This includes:

- Container/VM provisioning, firewall rules, backups (already managed)
- Post-provisioning setup: mount points, cron jobs, system configuration (via `null_resource` + `local-exec` with SSH)
- Operational maintenance: cleanup tasks, scheduled jobs, service configuration

The project follows a `null_resource` + `local-exec` pattern via SSH for operations that the `bpg/proxmox` provider doesn't natively support. See existing examples in:
- `docker-container.tf` — media mount point, docker prune cron
- `home_vm.tf` — bluetooth USB passthrough
- `zfs-datasets.tf` — ZFS dataset tuning
- `jellyfin-container.tf` — Jellyfin mount point

**Before implementing any operational change**, ask: "Can I express this as a Terraform resource?" If yes, use a `null_resource` with `local-exec` (consistent with the codebase pattern). Only fall back to scripts or manual steps when Terraform is genuinely impractical.

## Important Notes

1. **NEVER commit credentials** - terraform.tfvars and .env files are gitignored
2. **Check .claude/rules.md** for NPM documentation requirements
3. **Container disks are on local-zfs**, backups go to `local` (dir storage)
4. **Services are managed via Arcane** (`/root/docker/arcane/`) on LXC 101, not raw docker-compose
5. **Torrent client is qBittorrent** (Deluge was removed on 2026-12-14), **no VPN**
6. **Soularr `failed_import_denylist` must be `True`** — otherwise albums that fail Lidarr import get re-downloaded infinitely. Managed via `null_resource "soularr_failed_import_denylist"` in `docker-container.tf`.
7. **Torrent cleanup** — delete torrents with their data from the qBittorrent WebUI (`http://10.10.10.142:8090`) with "Also delete the files" checked. There is no automated torrent cleanup script anymore (the old `cleanup-torrents.sh`/`cleanup-deluge-ghost.sh` were Deluge-only and removed).
8. **MHA S01 already imported** — All 13 episodes have `hasFile=True` in Sonarr. The 26.2GB BD rip torrent was garbage data (Sonarr ignores it).
9. **LXC backup lock:mounted** — Bind mounts in LXC containers set `lock: mounted` in config, which PREVENTS vzdump from taking snapshots. Backups fail silently and accumulate forever. If the backup disk fills unexpectedly, check `pct list | grep locked` and see `docs/troubleshooting.md` for the fix.
10. **Jellyfin LXC 105 is managed by Terraform** — Created by a community script, then imported as `proxmox_virtual_environment_container.jellyfin` in `jellyfin-container.tf` with `ignore_changes` on several attributes. The same file configures the media mount, iGPU passthrough, and hardware transcoding. On rebuild, restore from PVE backup first: Jellyfin must be installed and started once before running `terraform apply -replace=null_resource.jellyfin_hw_transcoding`.
11. **Docker backup job is managed by Terraform again** — CT 101's job is `proxmox_backup_job.docker` in `backup.tf`; the `bpg/proxmox exclude-path` bug is resolved (see `docs/troubleshooting.md`).
12. **CFS lock authkey timeout** — If the web UI returns 401 but SSH works, the pmxcfs SQLite WAL may be bloated. Fix in `docs/troubleshooting.md`.
13. **docs/troubleshooting.md** — Reference this file for all known Proxmox/Provider bugs and workarounds.

## Bluetooth Passthrough (VM 100)

- **Device:** Realtek Bluetooth Radio (0bda:c821, RTL8821C), built-in on N100
- **Purpose:** FanLamp Pro ceiling fan BLE control via `ble_adv` custom component in HA
- **Host config:** `btusb` blacklisted via `/etc/modprobe.d/blacklist-btusb.conf` (needs initramfs rebuild + reboot)
- **Terraform note:** USB passthrough declared in `home_vm.tf` with `ignore_changes = [usb]` because API token can't pass real USB devices (root-only). Both usb0 (Zigbee) and usb1 (Bluetooth) are set via `null_resource` with `local-exec` via SSH.
- **Ha-ble-adv:** Installed via HACS, config via Duplicate Config method (FanLamp Pro app)
- **Full guide:** `docs/bluetooth-ceiling-fan-setup.md`