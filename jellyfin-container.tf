# Note: Import after community script creates the container:
#   terraform import proxmox_virtual_environment_container.jellyfin prxhp136/105
resource "proxmox_virtual_environment_container" "jellyfin" {
  node_name    = "prxhp136"
  vm_id        = 105
  started      = true
  unprivileged = true

  description = "Jellyfin media server (Ubuntu 24.04, 2 cores, 4GB RAM, 16GB disk, iGPU passthrough)"

  tags = ["community-script", "media", "jellyfin"]

  initialization {
    hostname = "jellyfin"
    ip_config {
      ipv4 {
        address = "${local.subnet_base}.${local.node_ips.jellyfin}/24"
        gateway = local.lan_gateway
      }
    }
  }

  cpu {
    cores = 2
  }

  memory {
    dedicated = 4096
    swap      = 512
  }

  disk {
    datastore_id = "local-zfs"
    size         = 16
  }

  network_interface {
    name        = "eth0"
    bridge      = "vmbr0"
    mac_address = "BC:24:11:46:95:DE"
    firewall    = false
  }

  features {
    fuse    = false
    keyctl  = true
    mknod   = false
    mount   = []
    nesting = true
  }

  operating_system {
    template_file_id = "local:vztmpl/ubuntu-24.04-standard_24.04-2_amd64.tar.zst"
    type             = "ubuntu"
  }

  console {
    enabled   = true
    tty_count = 2
    type      = "tty"
  }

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
}

# ZFS dataset for media (shared between LXC 101 and LXC 105)
# NOTE: Created once via `zfs create rpool/data/media` on Proxmox host.
# Dataset properties (recordsize, atime) are managed by Terraform in zfs-datasets.tf.
# Mount points are added via null_resource + local-exec.

# Mount point: LXC 105 media bind mount
resource "null_resource" "jellyfin_mount_point" {
  depends_on = [proxmox_virtual_environment_container.jellyfin]

  triggers = {
    container_id = 105
    mount_spec   = "/rpool/data/media,mp=/media,ro=1"
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct set 105 -mp0 /rpool/data/media,mp=/media,ro=1 && pct exec 105 -- mkdir -p /media'"
  }
}

# device_passthrough configured via SSH (Terraform provider lacks root@pam permission)
resource "null_resource" "jellyfin_device_passthrough" {
  depends_on = [
    proxmox_virtual_environment_container.jellyfin,
    null_resource.jellyfin_mount_point,
  ]

  triggers = {
    render_d128 = "/dev/dri/renderD128,uid=0,gid=993,mode=0666,deny_write=0"
    card0       = "/dev/dri/card0,uid=0,gid=44,mode=0666,deny_write=0"
  }

  provisioner "local-exec" {
    command = <<EOT
ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'bash -s' << 'REMOTE'
set -e
pct set 105 -dev0 /dev/dri/renderD128,uid=0,gid=993,mode=0666
pct set 105 -dev1 /dev/dri/card0,uid=0,gid=44,mode=0666
REMOTE
EOT
  }
}

# The community script left raw LXC lines that allow every device, keep all
# capabilities and mount serial/USB nodes. Jellyfin only needs dev0/dev1 (declared
# above) and read access to /media, so those lines are removed. Reboots the
# container, which also applies the read-only media mount. Idempotent.
resource "null_resource" "jellyfin_remove_legacy_access" {
  depends_on = [
    null_resource.jellyfin_mount_point,
    null_resource.jellyfin_device_passthrough,
  ]

  triggers = {
    version = "1"
  }

  provisioner "local-exec" {
    command = <<EOT
ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'bash -s' << 'REMOTE'
set -e
conf=/etc/pve/lxc/105.conf
old='^lxc\.(cgroup2\.devices\.allow: (a|c 18[89]:\* rwm)|cap\.drop:|mount\.entry: /dev/(serial/by-id|tty(USB|ACM)[01]) .*)[[:space:]]*$'
if grep -Eq "$old" "$conf"; then
  cp "$conf" /root/105.conf.before-hardening
  grep -Ev "$old" /root/105.conf.before-hardening > /root/105.conf.new
  cat /root/105.conf.new > "$conf"
  rm -f /root/105.conf.new
fi
pct reboot 105
# Fail the apply if /media is still writable
pct exec 105 -- findmnt -no OPTIONS /media | tr ',' '\n' | grep -qx ro
REMOTE
EOT
  }
}

# Hardware transcoding (Intel QSV + tone mapping) in Jellyfin's encoding.xml.
# Without it Jellyfin transcodes 4K HDR/Dolby Vision on CPU (~0.28x) and playback
# stutters on clients that cannot direct play (e.g. Android TV).
# The script is idempotent and restarts Jellyfin only if encoding.xml changes.
# Re-runs whenever the script changes. See docs/troubleshooting.md section 5.
resource "null_resource" "jellyfin_hw_transcoding" {
  depends_on = [
    proxmox_virtual_environment_container.jellyfin,
    null_resource.jellyfin_device_passthrough,
    null_resource.jellyfin_remove_legacy_access,
  ]

  triggers = {
    container_id = 105
    script_sha   = filesha256("${path.module}/scripts/jellyfin/set-encoding-options.sh")
  }

  provisioner "local-exec" {
    command = "ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'pct exec 105 -- bash -s' < ${path.module}/scripts/jellyfin/set-encoding-options.sh"
  }
}

# device_passthrough for Docker LXC 101 via SSH (Terraform provider lacks root@pam permission)
resource "null_resource" "docker_device_passthrough" {
  depends_on = [
    proxmox_virtual_environment_container.docker,
  ]

  triggers = {
    render_d128 = "/dev/dri/renderD128,uid=0,gid=0,mode=0666"
    card0       = "/dev/dri/card0,uid=0,gid=0,mode=0666"
  }

  provisioner "local-exec" {
    command = <<EOT
ssh -i ~/.ssh/homelab_key -o StrictHostKeyChecking=no root@${local.host_ip} 'bash -s' << 'REMOTE'
set -e
pct set 101 -dev0 /dev/dri/renderD128,uid=0,gid=0,mode=0666
pct set 101 -dev1 /dev/dri/card0,uid=0,gid=0,mode=0666
REMOTE
EOT
  }
}
