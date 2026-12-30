#!/usr/bin/env bash
# Local tests for cleanup-soulseek.sh. Usage: bash scripts/cleanup/test-cleanup-soulseek.sh
set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/cleanup-soulseek.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAIL=0
check() { if eval "$2"; then echo "ok   - $1"; else echo "FAIL - $1"; FAIL=1; fi; }

mkdir -p "$WORK"/{incomplete,failed_imports}/{old,new,empty}
touch "$WORK"/{incomplete,failed_imports}/new/keep.flac
touch -t 202001010000 "$WORK"/{incomplete,failed_imports}/old/stale.flac
SOULSEEK_DIR="$WORK" LOG_FILE="$WORK/log" bash "$SCRIPT"
check "stale files are removed" '[[ ! -e "$WORK/incomplete/old/stale.flac" && ! -e "$WORK/failed_imports/old/stale.flac" ]]'
check "recent files are kept" '[[ -e "$WORK/incomplete/new/keep.flac" && -e "$WORK/failed_imports/new/keep.flac" ]]'
check "empty subdirectories are removed" '[[ ! -d "$WORK/incomplete/empty" && ! -d "$WORK/incomplete/old" ]]'

rm -rf "$WORK"/{incomplete,failed_imports}/*
SOULSEEK_DIR="$WORK" LOG_FILE="$WORK/log" bash "$SCRIPT"
check "empty root directories survive (slskd needs incomplete/)" '[[ -d "$WORK/incomplete" && -d "$WORK/failed_imports" ]]'
exit $FAIL
