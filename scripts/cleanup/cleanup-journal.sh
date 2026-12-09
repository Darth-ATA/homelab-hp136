#!/bin/bash
set -euo pipefail
echo "=== Journal vacuum monthly (CT 101) ==="
journalctl --vacuum-time=7d 2>/dev/null || true
echo "Journal vacuum completed."
