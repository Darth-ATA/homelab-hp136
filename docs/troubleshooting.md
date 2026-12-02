# Troubleshooting — Known Proxmox Bugs & Workarounds

This document captures bugs and edge cases encountered in this homelab that are not obvious from the code alone.

---

## 1. Web UI 401 "authentication failure" despite correct password

**Symptom:** Login to `https://192.168.1.134:8006` returns `authentication failure (401)`. SSH login (`ssh -i ~/.ssh/homelab_key root@192.168.1.134`) works fine.

**Cause:** The Proxmox Cluster File System (`pmxcfs`) has a bloated SQLite WAL file that prevents the `authkey` lock from being acquired. Long-running instances accumulate a `config.db-wal` file that grows far larger than the main `config.db`.

**Diagnose:**
```bash
# Check pvedaemon logs for the specific error
ssh root@192.168.1.134 "journalctl -u pvedaemon -n 10"

# Look for: cfs-lock 'authkey' error: got lock request timeout
```

**Fix:**

```bash
ssh root@192.168.1.134

# 1. Checkpoint and truncate the bloated WAL
sqlite3 /var/lib/pve-cluster/config.db 'PRAGMA wal_checkpoint(TRUNCATE);'

# 2. Restart pve-cluster (pmxcfs)
systemctl restart pve-cluster

# 3. Restart proxy to clear stale tickets
systemctl restart pveproxy
```

**Note:** After the restart, `unix_chkpwd: password check failed for user (root)` in logs means the CFS issue is resolved — the failure is now a genuine password mismatch.

---

## 2. Silent backup failures — LXC lock:mounted

**Symptom:** Backup jobs appear to run but vzdump never creates snapshots. Old backup files accumulate on disk without being pruned. Eventually the backup storage fills up.

**Diagnose:**
```bash
# Check if backup disk is filling unexpectedly
ssh root@192.168.1.134 "df -h /var/lib/vz/dump"

# Check for locked containers
ssh root@192.168.1.134 "pct list | grep locked"

# Check container config for lock:mounted
ssh root@192.168.1.134 "grep 'lock: mounted' /etc/pve/lxc/*.conf"
```

**Cause:** When an LXC container has bind mounts (e.g., `mp0: /rpool/data/media,mp=/data`), Proxmox automatically sets `lock: mounted` in the container config. This prevents `vzdump` from creating snapshots, causing `CT is locked (mounted)`. The backup fails silently.

**Consequence:** Failed backups are NOT pruned automatically. They accumulate forever, consuming disk space at `local` (dir) storage.

**Fix:**

```bash
# 1. Remove the stale lock
ssh root@192.168.1.134 "sed -i '/^lock: mounted/d' /etc/pve/lxc/<VMID>.conf"

# 2. Force a manual backup + prune to clear failed dumps
ssh root@192.168.1.134 "vzdump <VMID> --storage local --mode snapshot --prune-backups 'keep-daily=1,keep-monthly=1'"

# 3. Clean old failed backup files manually if needed
ssh root@192.168.1.134 "ls -lh /var/lib/vz/dump/vzdump-lxc-<VMID>-*"
ssh root@192.168.1.134 "rm /var/lib/vz/dump/vzdump-lxc-<VMID>-<old-date>_*.vma.*"
```

**Prevention:** After any Terraform change that touches LXC bind mounts, verify the container doesn't have a stale lock. Add a post-apply check in the `null_resource`.

**History:** This caused LXC 101 backups to fail silently from Jun 24 2026. Two failed backups (82GB + 78GB) consumed 160GB before discovery.

---

## 3. bpg/proxmox `exclude-path` parse error (PVE 9.x)

**Symptom:** `terraform plan` fails with an error parsing `exclude-path` on `proxmox_backup_job` resources. The API returns `exclude-path` as a JSON array but the provider expects `CustomCommaSeparatedList`.

**Cause:** `bpg/proxmox` v0.106.0 + PVE 9.x have a type mismatch on the `exclude-path` attribute. The Proxmox API returns it as `["path1", "path2"]` (JSON array), but the provider schema uses `CustomCommaSeparatedList` and can't parse it on refresh.

**Workaround (applied):** The docker backup job was removed from Terraform state and config. It continues to run on PVE with its existing schedule, managed directly via the Proxmox UI.

**If you need to re-import or manage it:**
```bash
# Check if provider is fixed first
terraform plan

# If still broken, keep managing manually via PVE
# The backup job is created and scheduled outside Terraform

# Re-import only when provider is confirmed fixed:
terraform import proxmox_backup_job.docker prxhp136/docker-backup
```

**Status:** The docker backup job is the only one affected (it has `exclude-path` for `/data`). All other backup jobs in `backup.tf` work fine.

**Related:** There's a similar issue with the `nodes` attribute on `proxmox_storage` directory-type resources (see `proxmox-storage.tf`).

---

## 4. LXC 105 (jellyfin) no arranca — dispositivo `/dev/dri/card1` inexistente

**Symptom:** `pct start 105` falla con `Device /dev/dri/card1 does not exist`. El contenedor queda `stopped`.

**Cause:** `/etc/pve/lxc/105.conf` tiene `dev1: /dev/dri/card1,gid=44`, pero el host solo expone `/dev/dri/card0` y `/dev/dri/renderD128`. No hay `card1`. Proxmox se niega a arrancar el contenedor si un dispositivo passthrough no existe.

**Diagnose:**
```bash
# Ver dispositivos DRI disponibles en el host
ls -l /dev/dri/

# Ver configuración del contenedor
cat /etc/pve/lxc/105.conf | grep "^dev"
```

**Fix:**
```bash
# Eliminar la línea del dispositivo inexistente
sed -i '/^dev1: \/dev\/dri\/card1/d' /etc/pve/lxc/105.conf

# Arrancar el contenedor
pct start 105
```

**Prevención:** No añadir dispositivos passthrough en LXC configs que no existan en el host. Verificar con `ls /dev/dri/` antes de aplicar cambios de Terraform o manuales que toquen `device_passthrough`.

---

## 5. Jellyfin consume CPU en exceso (transcodificación por software)

**Symptom:** Jellyfin (LXC 105) usa altos porcentajes de CPU incluso sin reproducción activa. El ventilador del minipc sube de revoluciones.

**Cause:** `/etc/jellyfin/encoding.xml` dentro del contenedor tiene:
```xml
<HardwareAccelerationType>none</HardwareAccelerationType>
```
Aunque el dispositivo VA-API `/dev/dri/renderD128` esté pasado al contenedor, la aceleración de hardware está desactivada. Todo se procesa por CPU (`ffmpeg` por software). Además `EncodingThreadCount=-1` usa todos los hilos y `EnableThrottling=false` no los limita.

**Fix:**
```bash
# Dentro del contenedor 105
sed -i 's#<HardwareAccelerationType>none</HardwareAccelerationType>#<HardwareAccelerationType>Vaapi</HardwareAccelerationType>#' /etc/jellyfin/encoding.xml
systemctl restart jellyfin
```

**Verificar:** `pct exec 105 -- curl -s -o /dev/null -w "%{http_code}" http://localhost:8096` debe devolver `302`.

---

## 6. Ventilador del minipc ruidoso — governor de CPU en `performance`

**Symptom:** El ventilador del N100 suena fuerte continuamente. Temperaturas de zona 2/3/4 alrededor de 68 °C.

**Cause:** El governor de CPU está en `performance` (frecuencia máxima constante), generando más calor del necesario para un homelab de media.

**Diagnose:**
```bash
for g in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor; do echo "$g: $(cat "$g")"; done
```

**Fix:**
```bash
for g in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor; do echo "powersave" > "$g"; done
```

**Tradeoff:** `powersave` reduce calor y ruido del ventilador, pero los picos de CPU tardan un poco más en escalar frecuencia. Adecuado para un homelab de media.

---

## 7. Terraform `device_passthrough` no se puede gestionar vía token de API

**Symptom:** `terraform apply` falla con `HTTP 403: Permission check failed (configuring device passthrough is only allowed for root@pam)` al tocar `device_passthrough` de contenedores LXC.

**Cause:** El API de Proxmox requiere autenticarse exactamente como `root@pam` para configurar `device_passthrough` en contenedores LXC. Un token de API (incluso con `privsep=0` y rol `Administrator`) no pasa esa verificación porque el usuario autenticado es el token, no `root@pam`.

**Fix:**
1. Configurar `device_passthrough` manualmente en el host con `pct set <VMID> -dev0 /dev/dri/renderD128,gid=993` etc.
2. Añadir `device_passthrough` al bloque `ignore_changes` del `lifecycle` en los archivos `.tf` de los contenedores afectados, para que Terraform no intente modificarlo.

**Ejemplo en `jellyfin-container.tf` y `docker-container.tf`:**
```hcl
lifecycle {
  ignore_changes = [
    operating_system,
    unprivileged,
    vm_id,
    features,
    mount_point,
    device_passthrough,
  ]
}
```

---

## 8. `null_resource.zfs_snapshot_prune_manual` falla vía Terraform local-exec SSH

**Symptom:** `terraform apply` falla ejecutando `/usr/local/bin/cleanup-zfs-snapshots.sh` vía SSH desde Terraform (exit status 1), pero el script funciona correctamente al ejecutarse directamente en el host Proxmox.

**Cause:** Entorno diferente al ejecutar vía SSH non-interactive desde Terraform (variables de entorno, PATH, etc.).

**Workaround:** El prune de snapshots ZFS ya corre por cron (`zfs_snapshot_prune_cron`). El recurso manual no es crítico. Eliminar el bloque `null_resource.zfs_snapshot_prune_manual` de `cleanup.tf` y del estado con `terraform state rm`.

---

## 4. Docker backup job orphaned from Terraform

**Symptom:** `backup.tf` has the docker backup job commented out with a note. The job still exists and runs on PVE, but Terraform doesn't manage it.

**Context:** See issue #3 above — the `exclude-path` provider bug forced us to remove it from Terraform.

**What happens if you run `terraform apply`:** Terraform will NOT delete the job (it's not in state). The job will continue running as configured in PVE.

**When to re-import:** Only after confirming `bpg/proxmox` has fixed the `exclude-path` parsing issue. Then uncomment the resource in `backup.tf` and run:
```bash
terraform import proxmox_backup_job.docker prxhp136/docker-backup
```
