#!/bin/bash
set -euo pipefail
echo "=== Docker prune weekly (CT 101) ==="
docker image prune -f --filter "until=168h" 2>/dev/null || true
docker container prune -f 2>/dev/null || true
docker network prune -f 2>/dev/null || true
docker builder prune -f 2>/dev/null || true
echo "Docker prune completed."
