#!/usr/bin/env bash
set -euo pipefail

# assert-baseline.sh — verify the running parity rig actually reproduces
# WSLg's Wayland constraint set: reachable socket, wl_shm / wl_compositor /
# xdg_wm_base announced, and — the property this whole rig exists to
# reproduce — zero zwp_linux_dmabuf_v1 globals. WSLg's Weston never offers
# dmabuf; upstream aquamarine hard-requires it and dies with no fallback,
# which is exactly the failure adapters/hyprland's patches (Tasks 6-11) fix.
# See docs/parity-rig.md for the full writeup.
#
# Works against either rig.sh mode (headless or --rdp) unmodified: both
# bind the same socket name, only the transport underneath differs.
#
# wl_seat deviation from the original task brief: verified empirically
# (weston(1) manpage — "[RDP backend] each connecting client has its own
# seat" — plus direct testing) that weston's headless backend has no input
# source at all, and its rdp backend only creates a seat once an actual RDP
# peer has connected. Neither headless automation nor an idle --rdp
# listener will ever announce one, so it is logged as informational, not
# asserted. This doesn't affect what the rig is *for*: aquamarine's
# allocator failure happens during backend creation, before Hyprland does
# anything seat-dependent (confirmed — see docs/parity-rig.md's recorded
# baseline).
#
# Usage: assert-baseline.sh

SOCKET_NAME="wsl-parity-0"

log() { echo "[assert-baseline] $*" >&2; }
fail() {
  echo "[assert-baseline] FAIL: $*" >&2
  exit 1
}

[[ -n "${XDG_RUNTIME_DIR:-}" ]] || fail "XDG_RUNTIME_DIR is not set"

SOCKET_PATH="${XDG_RUNTIME_DIR}/${SOCKET_NAME}"
[[ -S "${SOCKET_PATH}" ]] \
  || fail "socket ${SOCKET_PATH} does not exist — is the rig running? (tools/parity-rig/rig.sh start)"
log "ok: socket ${SOCKET_PATH} exists"

command -v wl-paste >/dev/null 2>&1 \
  || fail "wl-paste not found (needed for the WAYLAND_DEBUG global-listing probe)"

# probe_globals <WAYLAND_DISPLAY value> — every "wl_registry#N.global(...)"
# line WAYLAND_DEBUG prints while wl-paste -l connects and enumerates
# globals, one interface name per line. wl-paste -l always exits 0 whether
# or not the clipboard has anything to list, so this reads its connection
# handshake only, never depending on actual clipboard contents. Wrapped in
# `timeout` since this must never hang an automated check.
probe_globals() {
  WAYLAND_DISPLAY="$1" WAYLAND_DEBUG=1 timeout 5 wl-paste -l 2>&1 \
    | grep -o 'global([0-9]*, "[^"]*"' \
    | sed -E 's/.*"([^"]*)"/\1/'
}

globals="$(probe_globals "${SOCKET_NAME}" || true)"
[[ -n "${globals}" ]] \
  || fail "no wl_registry globals seen connecting to ${SOCKET_NAME} — weston may be dead or the probe timed out; check build/rig/weston.log"

dmabuf_count="$(grep -c '^zwp_linux_dmabuf_v1$' <<<"${globals}" || true)"
[[ "${dmabuf_count}" -eq 0 ]] \
  || fail "rig advertises zwp_linux_dmabuf_v1 (count=${dmabuf_count}) — this does NOT reproduce WSLg; check weston is using --renderer=pixman, not gl"
log "ok: zwp_linux_dmabuf_v1 not advertised (count=0) — matches WSLg"

for iface in wl_shm wl_compositor xdg_wm_base; do
  grep -qx "${iface}" <<<"${globals}" \
    || fail "${iface} not announced — rig is missing a core global WSLg always offers"
  log "ok: ${iface} announced"
done

if grep -qx wl_seat <<<"${globals}"; then
  log "ok: wl_seat announced (an RDP peer must be connected)"
else
  log "note: wl_seat not announced — expected with no input source attached (headless, or --rdp with no xfreerdp peer connected yet); see this script's header comment"
fi

# Informational only, read-only, and only if the live desktop happens to be
# up right now — never required, never touched otherwise. wayland-1 is NOT
# a valid WSLg stand-in (it offers dmabuf); it's probed here purely to show
# the technique actually distinguishes "has dmabuf" from "doesn't".
if [[ -S "${XDG_RUNTIME_DIR}/wayland-1" ]]; then
  live_count="$(grep -c '^zwp_linux_dmabuf_v1$' <<<"$(probe_globals wayland-1 || true)" || true)"
  log "info: live desktop socket wayland-1 advertises zwp_linux_dmabuf_v1 count=${live_count} (contrast only, not asserted)"
fi

log "PASS"
