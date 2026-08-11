#!/usr/bin/env bash
set -euo pipefail

# view.sh — launch an interactive xfreerdp client against the parity rig's
# RDP backend (`rig.sh start --rdp`) for eyeball checks. Manual use only:
# this opens a GUI window and blocks until it's closed, so it is never run
# from an automated check.
#
# Usage:
#   view.sh              # connect for real
#   view.sh --dry-run    # print the xfreerdp command instead of running it
#                         # (used to verify command construction without a
#                         # display — see docs/parity-rig.md)

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"

RIG_DIR="${REPO_ROOT}/build/rig"
MODE_FILE="${RIG_DIR}/mode"
RDP_ADDRESS="127.0.0.1"
RDP_PORT="33890"

log() { echo "[view] $*" >&2; }
err() { echo "[view] ERROR: $*" >&2; }

usage() {
  echo "Usage: $(basename -- "$0") [--dry-run]" >&2
  exit 1
}

dry_run=0
case "${1:-}" in
  --dry-run)
    dry_run=1
    ;;
  "") ;;
  *) usage ;;
esac

if [[ ! -f "${MODE_FILE}" ]] || [[ "$(cat -- "${MODE_FILE}")" != "rdp" ]]; then
  err "rig is not running in --rdp mode — start it first: tools/parity-rig/rig.sh start --rdp"
  exit 1
fi

cmd=(xfreerdp "/v:${RDP_ADDRESS}:${RDP_PORT}" "/cert:ignore" "/size:1920x1080")

if [[ "${dry_run}" -eq 1 ]]; then
  printf '%q ' "${cmd[@]}"
  printf '\n'
  exit 0
fi

log "connecting: ${cmd[*]}"
exec "${cmd[@]}"
