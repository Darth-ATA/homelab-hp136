#!/bin/bash
#===============================================================================
# Run the Home Assistant template tests against the deployed configuration
#===============================================================================
# The assertions live in scripts/test-ha-templates.py and run inside the Home
# Assistant container, because they import Home Assistant's own template engine.
# Rendering the templates with anything else is how this repository shipped two
# real bugs, so the harness deliberately uses the real engine with fake data.
#
# The script refuses to run when the configuration deployed on the VM differs
# from the version in this repository: a test that validates a file you are not
# about to ship is worse than no test.
#
# Usage:
#   ./test-ha-templates.sh              Verify the deployed copy matches, then test
#   ./test-ha-templates.sh --allow-drift  Test whatever is deployed, even if stale
#
# Exit codes:
#   0  all assertions passed
#   1  one or more assertions failed
#   2  could not run (no connectivity, missing prerequisites, drift)
#
# Prerequisites:
#   - SSH key authentication configured for the Proxmox host
#   - Home Assistant VM (100) running with the QEMU guest agent
#===============================================================================

set -Eeuo pipefail

#-------------------------------------------------------------------------------
# Configuration
#-------------------------------------------------------------------------------
VM_ID="100"
PROXMOX_HOST="10.10.10.134"
SSH_KEY="$HOME/.ssh/homelab_key"
CONTAINER="homeassistant"
REMOTE_CONFIG="/config/configuration.yaml"
TEST_FILE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/test-ha-templates.py"
REPO_CONFIG="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../ha-config" && pwd -P)/configuration.yaml"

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

Run the template unit tests inside the Home Assistant container on VM ${VM_ID}.

Options:
  --allow-drift  Run even when the deployed configuration differs from the repository
  -h, --help     Show this help
EOF
}

ALLOW_DRIFT=false
for arg in "$@"; do
    case "$arg" in
        --allow-drift) ALLOW_DRIFT=true ;;
        -h|--help) usage; exit 0 ;;
        *) log_error "Unknown argument: $arg"; usage; exit 1 ;;
    esac
done

#-------------------------------------------------------------------------------
# Prerequisites
#-------------------------------------------------------------------------------
log_info "Checking prerequisites..."
for required in "$SSH_KEY" "$TEST_FILE" "$REPO_CONFIG"; do
    if [[ ! -f "$required" ]]; then
        log_error "Missing file: $required"
        exit 2
    fi
done

guest_exec() {
    # Runs a command inside VM ${VM_ID}; stdout is the raw command output.
    # The command is wrapped in single quotes for the remote shell, so it must
    # not contain single quotes of its own.
    ssh -i "$SSH_KEY" -o ConnectTimeout=10 -o StrictHostKeyChecking=no \
        "root@${PROXMOX_HOST}" "qm guest exec ${VM_ID} --timeout ${1} -- /bin/sh -c '$2'" \
        2>/dev/null
}

guest_capture() {
    # Runs a command inside VM ${VM_ID} and extracts out-data from the JSON reply.
    guest_exec "$1" "$2" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("out-data") or "", end="")'
}

if ! ssh -i "$SSH_KEY" -o ConnectTimeout=10 -o StrictHostKeyChecking=no \
        "root@${PROXMOX_HOST}" "qm status ${VM_ID}" >/dev/null 2>&1; then
    log_error "Cannot reach VM ${VM_ID} on ${PROXMOX_HOST}"
    exit 2
fi
if ! guest_exec 10 "docker inspect -f {{.State.Running}} ${CONTAINER}" | grep -q true; then
    log_error "Container '${CONTAINER}' is not running on VM ${VM_ID}"
    exit 2
fi
log_success "Prerequisites validated"

#-------------------------------------------------------------------------------
# Drift gate: the tests must describe what is deployed
#-------------------------------------------------------------------------------
REPO_HASH="$(shasum -a 256 "$REPO_CONFIG" | cut -d' ' -f1)"
REMOTE_HASH="$(guest_capture 60 "docker exec ${CONTAINER} sha256sum ${REMOTE_CONFIG} | cut -c1-64" | tr -d '\r')"

if [[ -z "$REMOTE_HASH" ]]; then
    log_error "Could not read ${REMOTE_CONFIG} inside the container"
    exit 2
fi

if [[ "$REPO_HASH" != "$REMOTE_HASH" ]]; then
    log_warn "The deployed configuration differs from the repository"
    echo "  repo: ${REPO_HASH:0:16}"
    echo "  vm  : ${REMOTE_HASH:0:16}"
    if ! $ALLOW_DRIFT; then
        log_error "Deploy first (./scripts/deploy-ha-config.sh configuration.yaml) or pass --allow-drift"
        exit 2
    fi
    log_warn "Continuing anyway (--allow-drift): the result describes the VM, not the repository"
else
    log_success "Deployed configuration matches the repository (${REPO_HASH:0:16})"
fi

#-------------------------------------------------------------------------------
# Ship the test into the container and run it
#-------------------------------------------------------------------------------
B64="$(base64 < "$TEST_FILE" | tr -d '\n')"
PAYLOAD=$(( ${#B64} / 1024 + 1 ))
log_info "Running the suite inside ${CONTAINER} (~${PAYLOAD} KiB of source)..."

set +e
RAW="$(guest_exec 300 "echo ${B64} | base64 -d | docker exec -i ${CONTAINER} python3 -")"
STATUS=$?
set -e

# The guest agent reports stdout and stderr separately, and a Python traceback
# lands on stderr. Dropping it turns a crash into a bare "tests failed", so both
# streams are printed.
OUTPUT="$(echo "$RAW" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("out-data") or "", end="")')"
ERRORS="$(echo "$RAW" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("err-data") or "", end="")')"

if [[ -n "$OUTPUT" ]]; then
    echo "$OUTPUT"
fi
if [[ -n "$ERRORS" ]]; then
    log_warn "stderr from the container:"
    echo "$ERRORS" | sed 's/^/  /'
fi

if [[ -z "$OUTPUT" && -z "$ERRORS" ]]; then
    log_error "The suite produced no output (exit ${STATUS}); check that Home Assistant is healthy"
    exit 2
fi

if echo "$OUTPUT" | grep -q "^OK: "; then
    log_success "Template tests passed"
    exit 0
fi

log_error "Template tests failed"
exit 1
