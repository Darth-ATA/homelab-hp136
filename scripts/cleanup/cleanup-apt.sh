#!/bin/bash
set -euo pipefail
echo "=== APT cleanup weekly (CT 101) ==="
apt-get clean 2>/dev/null || true
rm -rf /var/lib/apt/lists/* 2>/dev/null || true
apt-get autoclean -y 2>/dev/null || true
echo "APT cleanup completed."
