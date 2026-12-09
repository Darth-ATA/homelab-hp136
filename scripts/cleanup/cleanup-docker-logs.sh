#!/bin/bash
set -euo pipefail
echo "=== Docker log rotation config (CT 101) ==="
DAEMON_JSON="/etc/docker/daemon.json"
mkdir -p /etc/docker
cat > "$DAEMON_JSON" << 'EOF'
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  }
}
EOF
systemctl restart docker 2>/dev/null || service docker restart 2>/dev/null || true
find /var/lib/docker/containers -name "*.json" -type f -size +10M -exec truncate -s 0 {} \; 2>/dev/null || true
echo "Docker log rotation configured."
