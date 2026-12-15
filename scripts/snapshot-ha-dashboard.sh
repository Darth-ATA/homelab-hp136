#!/bin/bash
#===============================================================================
# Snapshot the Home Assistant dashboard into the repository
#===============================================================================
# The Lovelace dashboard is edited in the UI, so it lives in
# /config/.storage/lovelace.dashboard_dashboard and has no YAML source. This
# script pulls the current version down into ha-config/.storage/ so UI changes
# are versioned like the rest of the configuration.
#
# Run it after editing the dashboard in the UI, then commit the result.
#
# Usage:
#   ./snapshot-ha-dashboard.sh              Pull and show what changed
#   ./snapshot-ha-dashboard.sh --check      Only report whether it drifted
#
# Prerequisites:
#   - SSH key authentication configured for Proxmox host
#   - Home Assistant VM (100) must be running
#   - QEMU guest agent must be running inside the VM
#===============================================================================

set -Eeuo pipefail

#-------------------------------------------------------------------------------
# Configuration
#-------------------------------------------------------------------------------
VM_ID="100"
PROXMOX_HOST="10.10.10.134"
SSH_KEY="$HOME/.ssh/homelab_key"
REMOTE_DIR="/mnt/data/supervisor/homeassistant"
STORAGE_KEY="lovelace.dashboard_dashboard"
LOCAL_FILE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../ha-config" && pwd -P)/.storage/${STORAGE_KEY}"

#-------------------------------------------------------------------------------
# Colors
#-------------------------------------------------------------------------------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()    { echo -e "${BLUE}[INFO]${NC} $*"; }
log_success() { echo -e "${GREEN}[OK]${NC}   $*"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC} $*"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; }

#-------------------------------------------------------------------------------
# Help
#-------------------------------------------------------------------------------
usage() {
    cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Snapshot the UI-managed Lovelace dashboard from VM ${VM_ID} into the repository.

Options:
  --check     Report whether the repository copy is stale, change nothing
  -h, --help  Show this help

Without options the file is pulled and a summary of the change is printed.
EOF
}

CHECK_ONLY=false
for arg in "$@"; do
    case "$arg" in
        --check) CHECK_ONLY=true ;;
        -h|--help) usage; exit 0 ;;
        *) log_error "Unknown argument: $arg"; usage; exit 1 ;;
    esac
done

#-------------------------------------------------------------------------------
# Prerequisites
#-------------------------------------------------------------------------------
log_info "Checking prerequisites..."
if [[ ! -f "$SSH_KEY" ]]; then
    log_error "SSH key not found: $SSH_KEY"
    exit 1
fi
if ! ssh -i "$SSH_KEY" -o ConnectTimeout=10 -o StrictHostKeyChecking=no \
        "root@${PROXMOX_HOST}" "qm status ${VM_ID}" >/dev/null 2>&1; then
    log_error "Cannot reach VM ${VM_ID} on ${PROXMOX_HOST}"
    exit 1
fi
log_success "Prerequisites validated"

REMOTE_PATH="${REMOTE_DIR}/.storage/${STORAGE_KEY}"

#-------------------------------------------------------------------------------
# Pull
#-------------------------------------------------------------------------------
log_info "Reading ${STORAGE_KEY} from VM ${VM_ID}..."
B64="$(ssh -i "$SSH_KEY" -o StrictHostKeyChecking=no "root@${PROXMOX_HOST}" \
        "qm guest exec ${VM_ID} --timeout 60 -- /bin/sh -c 'base64 -w0 ${REMOTE_PATH}'" \
        2>/dev/null | python3 -c 'import json,sys; print(json.load(sys.stdin)["out-data"])')"

if [[ -z "$B64" ]]; then
    log_error "Empty response reading ${REMOTE_PATH}"
    log_error "Guest agent may be down, or the dashboard was never opened in the UI."
    exit 1
fi

TMP_FILE="$(mktemp)"
# shellcheck disable=SC2064
trap "rm -f '$TMP_FILE'" EXIT
echo "$B64" | base64 -d > "$TMP_FILE"

if ! python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$TMP_FILE" 2>/dev/null; then
    log_error "The downloaded file is not valid JSON; refusing to write it"
    exit 1
fi

NEW_HASH="$(shasum -a 256 "$TMP_FILE" | cut -c1-16)"
if [[ -f "$LOCAL_FILE" ]]; then
    OLD_HASH="$(shasum -a 256 "$LOCAL_FILE" | cut -c1-16)"
else
    OLD_HASH="(none)"
fi

#-------------------------------------------------------------------------------
# Compare and report
#-------------------------------------------------------------------------------
summarize() {
    python3 - "$1" "$2" <<'PY'
import json
import sys

def cards(path):
    cfg = json.load(open(path))["data"]["config"]
    out = []
    for view in cfg.get("views", []):
        for section in view.get("sections", []):
            for card in section.get("cards", []):
                out.append(card.get("title") or card.get("type") or "?")
    return out

old, new = cards(sys.argv[1]), cards(sys.argv[2])
if old == new:
    print("  cards: titles and order unchanged")
else:
    print("  cards before:", ", ".join(old))
    print("  cards now   :", ", ".join(new))
PY
}

if [[ "$OLD_HASH" == "$NEW_HASH" ]]; then
    log_success "No changes: the repository already matches the VM ($NEW_HASH)"
    exit 0
fi

if $CHECK_ONLY; then
    log_warn "The repository copy is stale"
    echo "  repo: $OLD_HASH"
    echo "  vm  : $NEW_HASH"
    log_info "Run $(basename "$0") without --check to update it"
    exit 2
fi

mkdir -p "$(dirname "$LOCAL_FILE")"
summarize "$LOCAL_FILE" "$TMP_FILE" 2>/dev/null || true
cp "$TMP_FILE" "$LOCAL_FILE"

log_success "Updated: $LOCAL_FILE"
echo "  before: $OLD_HASH"
echo "  after : $NEW_HASH"
log_info "Review the diff and commit it"
