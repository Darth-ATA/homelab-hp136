#!/bin/bash
set -euo pipefail
echo "=== Old backup retention: keep last 3 per VM/CT (host) ==="
DUMP_DIR="/var/lib/vz/dump"
mkdir -p "$DUMP_DIR"
for vmid in $(ls "$DUMP_DIR"/vzdump-*.vma.zst "$DUMP_DIR"/vzdump-*.tar.zst 2>/dev/null | sed -n 's/.*vzdump-\([0-9]*\)-.*/\1/p' | sort -u); do
    count=$(ls "$DUMP_DIR"/vzdump-${vmid}-* 2>/dev/null | wc -l)
    if [ "$count" -gt 3 ]; then
        ls -t "$DUMP_DIR"/vzdump-${vmid}-* 2>/dev/null | tail -n +4 | while read -r old; do
            echo "Removing old backup: $old"
            rm -f "$old"
        done
    fi
done
echo "Old backup cleanup completed."
