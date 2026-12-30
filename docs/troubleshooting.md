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

**Historical workaround:** The Docker backup job was removed from Terraform state and config and managed directly in the Proxmox UI.

**Status (resolved):** The `exclude-path` fix is available in `bpg/proxmox` >= 0.119.0. `main.tf` requires `>= 0.125.0, < 0.126.0`, and the Docker backup job is managed by Terraform again as `proxmox_backup_job.docker` in `backup.tf`, with `/data/frigate` excluded.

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

## 5. Jellyfin consume CPU en exceso / reproducción entrecortada en la TV (transcodificación por software)

**Symptom:**
- Jellyfin (LXC 105) usa altos porcentajes de CPU; el ventilador del minipc sube de revoluciones; load del host >10.
- Películas 4K HDR/Dolby Vision (HEVC 10-bit) se entrecortan en clientes que necesitan transcodificar (p. ej. *Jellyfin for Android TV*), mientras que en el Mac van bien (allí se hace DirectStream: `-codec:v copy`).
- En `/var/log/jellyfin/FFmpeg.Transcode-*.log` aparece `libx264` y `speed=` < 1.0x (observado: `fps=6.8 speed=0.28x`).

**Cause:** `/etc/jellyfin/encoding.xml` dentro del contenedor tiene:
```xml
<HardwareAccelerationType>none</HardwareAccelerationType>
```
Aunque `/dev/dri/renderD128` esté pasado al contenedor (`dev0: /dev/dri/renderD128,gid=993` en `/etc/pve/lxc/105.conf`) y el usuario `jellyfin` esté en los grupos `render`/`video`, la aceleración por hardware está desactivada y todo se transcodifica por CPU (2 cores).

> ⚠️ **Este ajuste ya se revirtió una vez** (estaba en `Vaapi` y apareció de nuevo en `none`, probablemente tras una restauración/reinstalación de Jellyfin). Por eso ahora lo aplica Terraform.

**Fix (Terraform):** `null_resource.jellyfin_hw_transcoding` (`jellyfin-container.tf`) ejecuta `scripts/jellyfin/set-encoding-options.sh` dentro del LXC 105. Se re-ejecuta cuando cambia el script.

- Prepara los cambios en una copia temporal y verifica que estén todos los valores y todos los códecs de decodificación por hardware. Si falta alguno, falla sin modificar `encoding.xml`, crear un backup ni llamar a `systemctl`.
- Si el resultado es idéntico, termina sin crear un backup ni llamar a `systemctl`.
- Si hay cambios, guarda el contenido original en `encoding.xml.bak` antes de detener Jellyfin. Escribe el resultado sobre el archivo existente, sin reemplazarlo, para conservar el enlace simbólico, los permisos y las ACL, y vuelve a arrancar Jellyfin.
- Si falla la parada, la escritura o el arranque, restaura el contenido de `encoding.xml.bak` en `encoding.xml` e intenta arrancar Jellyfin de nuevo.

```bash
# Re-aplicar a mano (p. ej. tras restaurar el LXC 105 desde backup o reinstalar Jellyfin)
terraform apply -replace=null_resource.jellyfin_hw_transcoding
```
Requiere que Jellyfin ya esté instalado y haya arrancado una vez (si `encoding.xml` no existe, el script falla con un error explícito).

**Equivalente en la UI (Dashboard → Reproducción → Transcodificación):** si se cambia algo aquí, actualizar también el script o Terraform lo pisará en el próximo `-replace`.

| Ajuste | Valor |
|---|---|
| Aceleración por hardware | `Intel QuickSync (QSV)` |
| Dispositivo QSV | `/dev/dri/renderD128` |
| Decodificación por hardware | todos los códecs (H264, HEVC, MPEG2, VC1, VP8, VP9, AV1, HEVC 10bit, VP9 10bit, HEVC RExt 8/10/12bit) |
| Preferir decodificadores DXVA/VA-API nativos | ❌ |
| Activar codificación por hardware | ✅ |
| Codificadores Intel low-power H.264 / HEVC | ❌ (requieren firmware HuC configurado en el host) |
| Permitir codificación HEVC / AV1 | ❌ (H.264 = máxima compatibilidad con la TV) |
| Mapeo de tonos VPP | ✅ (HDR10) |
| Mapeo de tono (OpenCL) | ✅ `bt2390` (necesario para Dolby Vision) |
| Limitar transcodificaciones (throttling) | ✅ |
| Borrar segmentos | ✅ (el disco del LXC 105 es de solo 16 GB) |

Resultado en `encoding.xml`: `HardwareAccelerationType=qsv`, `EnableHardwareEncoding=true`, `EnableTonemapping=true`, `EnableVppTonemapping=true`, `EnableThrottling=true`, `EnableSegmentDeletion=true`.

**Verificar:**
```bash
# 1. Ajuste persistido
pct exec 105 -- grep -E "HardwareAccelerationType|EnableTonemapping" /etc/jellyfin/encoding.xml

# 2. Prueba de QSV + tone mapping OpenCL sobre un 4K HDR (10 s, salida a /dev/null)
pct exec 105 -- /usr/lib/jellyfin-ffmpeg/ffmpeg -hide_banner -nostats -loglevel error -progress pipe:1 \
  -init_hw_device vaapi=va:/dev/dri/renderD128 -init_hw_device qsv=qs@va -filter_hw_device qs \
  -hwaccel qsv -hwaccel_output_format qsv -ss 600 -t 10 -i "/media/movies/<película 4K HDR>.mkv" -an -sn \
  -vf "scale_qsv=w=1920:h=-1,hwmap=derive_device=opencl,tonemap_opencl=format=nv12:tonemap=bt2390,hwmap=derive_device=qsv:reverse=1" \
  -c:v h264_qsv -preset veryfast -f null - | grep -E "^(fps|speed)="
```
Esperado: `speed` > 1.0x (observado en el N100: `fps≈60 speed≈2.5x` frente a `0.28x` por CPU). En reproducción real, el log `FFmpeg.Transcode-*.log` debe mostrar `h264_qsv` en lugar de `libx264`.

**Nota:** si con QSV activo sigue entrecortándose, revisar el disco: `rpool` es un único SSD SATA de 512 GB al ~83 % de uso, y con qBittorrent/Sonarr activos se han observado picos de ~95 % iowait en el host (`top`, `zpool iostat -v 2`).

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

## 9. Escrituras muy lentas o bloqueadas — SSD sin TRIM

**Symptom:** Los backups tardan varias veces más de lo normal y se frenan. `dmesg` muestra `task txg_sync blocked for more than 122 seconds`. SMART no reporta errores.

**Diagnose:**
```bash
ssh root@10.10.10.134 "zpool status -t rpool; zpool iostat -l rpool 10 4"
```
Ignorar la primera fila de `iostat` (promedio desde el arranque). `(untrimmed)` junto con `total_wait write` en segundos indica este problema.

**Fix:**
```bash
ssh root@10.10.10.134 "zpool trim -r 200M rpool"
ssh root@10.10.10.134 "zpool status -t rpool"  # progreso
```

**Prevention:** `null_resource.zfs_weekly_trim_cron` (`zfs-datasets.tf`) ejecuta un TRIM todos los domingos a las 08:00.

**History:** El 2026-12-30 las escrituras esperaban 2-3 s con el pool casi lleno. Tras el TRIM completo bajaron a 1-2 ms, aunque también había menos carga de escritura.
