#!/usr/bin/env bash
# Local tests for check-backup-status.sh (curl and logger are stubbed, no host needed).
# Usage: bash scripts/test-check-backup-status.sh   (bash 4.2+)
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/check-backup-status.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAIL=0
ALL=(100 101 102 103 104 105)

check() { if eval "$2"; then echo "ok   - $1"; else echo "FAIL - $1"; FAIL=1; fi; }

# The script resets PATH, so stub commands with exported functions.
curl() { printf '%s\n' "$@" >> "$WORK/curl"; return "${CURL_RC:-0}"; }
logger() { :; }
export -f curl logger
export WORK

setup() { rm -rf "${WORK:?}"/*; mkdir "$WORK/dump"; : > "$WORK/index"; }
task() { # vmid status [age_seconds]
  local ts; ts=$(printf '%08X' $(( $(date +%s) - ${3:-3600} )))
  echo "UPID:pve:00059E1F:042AA696:$ts:vzdump:$1:root@pam: $ts $2" >> "$WORK/index"
}
dump() { # vmid [age_hours]
  local kind=lxc ext=tar.zst; [[ $1 == 100 ]] && kind=qemu ext=vma.zst
  local f="$WORK/dump/vzdump-$kind-$1-2026_01_01-00_00_00.$ext"
  echo data > "$f"
  [[ -z "${2:-}" ]] || touch -t "$(printf '%(%Y%m%d%H%M)T' $(( $(date +%s) - $2 * 3600 )))" "$f"
}
run() {
  out="$(INDEX_FILE="$WORK/index" DUMP_DIR="$WORK/dump" LOG_FILE="$WORK/log" STATE_FILE="$WORK/state" \
    TELEGRAM_BOT_TOKEN=x TELEGRAM_CHAT_ID=y bash "$SCRIPT" 2>&1)"; rc=$?
  sent="$(cat "$WORK/curl" 2>/dev/null)"
}

setup; for v in "${ALL[@]}"; do task "$v" OK; dump "$v"; done; run
check "all backups present: exit 0, OK, no alert" '[[ $rc -eq 0 && "$out" == *"OK: All backups"* && -z "$sent" ]]'

setup; run
check "no backup ran at all: exit 1" '[[ $rc -eq 1 ]]'
check "no backup ran at all: alert names all six guests" '[[ "$sent" == *"Failed: 6 of 6"* && "$sent" == *"VM 104 (vaultwarden)"* ]]'
check "no backup ran at all: never reports success" '! grep -q "completed successfully" "$WORK/log"'
check "no backup ran at all: state is unhealthy" 'grep -q "PREVIOUS_STATE=\"unhealthy\"" "$WORK/state"'

setup; for v in "${ALL[@]}"; do dump "$v"; done; dump 101 30; run
check "stale backup file: only that guest is reported" '[[ $rc -eq 1 && "$sent" == *"Failed: 1 of 6"* && "$sent" == *"VM 101 (docker)"* ]]'

setup; for v in "${ALL[@]}"; do dump "$v"; done; : > "$WORK/dump/vzdump-lxc-102-2026_01_01-00_00_00.tar.zst"; run
check "empty backup file counts as missing" '[[ $rc -eq 1 && "$sent" == *"VM 102 (tailscale)"* ]]'

setup; for v in "${ALL[@]}"; do dump "$v"; done; task 100 "job errors"; run
check "failed task: exit 1 with its status" '[[ $rc -eq 1 && "$sent" == *"VM 100 (home-assistant)"*"job errors"* ]]'
check "failed task: keeps the FAILED log line" 'grep -q "Backup FAILED for VM 100 (home-assistant): job errors" "$WORK/log"'

setup; for v in "${ALL[@]}"; do dump "$v"; done; task 100 "job errors" 7200; task 100 OK 3600; run
check "failure followed by a good retry is healthy" '[[ $rc -eq 0 && -z "$sent" ]]'

setup; for v in "${ALL[@]}"; do dump "$v"; done; task 100 "job errors" 90000; run
check "failure older than 24h is ignored" '[[ $rc -eq 0 ]]'

setup; for v in "${ALL[@]}"; do dump "$v"; done
printf 'PREVIOUS_STATE="unhealthy"\nLAST_ALERT_TIME="0"\n' > "$WORK/state"; run
check "recovery: notifies once and turns healthy" '[[ $rc -eq 0 && "$sent" == *"All OK"* ]] && grep -q "PREVIOUS_STATE=\"healthy\"" "$WORK/state"'

setup; export CURL_RC=22; run; unset CURL_RC
check "rejected Telegram message is logged, not reported as sent" 'grep -q "Failed to send Telegram" "$WORK/log" && ! grep -q "alert sent" "$WORK/log"'

exit $FAIL
