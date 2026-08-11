#!/usr/bin/env bash
set -euo pipefail

# rig.sh — start/stop/status a session-scoped Weston compositor that stands
# in for WSLg's own Weston: pixman renderer (no GPU, no zwp_linux_dmabuf_v1),
# listening on socket "wsl-parity-0" under this session's real
# XDG_RUNTIME_DIR. See docs/parity-rig.md for why this reproduces WSLg's
# constraint set and how the two backends below differ.
#
#   rig.sh start [--rdp] [--width N] [--height N]
#                          # headless (default, automation) or rdp (eyeball
#                          # checks via view.sh; also the real compositor ->
#                          # RDP transport hop WSLg itself uses). Size
#                          # defaults to 1920x1080; pass a different one to
#                          # prove a client tracks the host instead of a
#                          # hardcoded mode.
#   rig.sh stop
#   rig.sh status
#
# Session-scoped and pidfile-anchored throughout (trap 5 in docs/traps.md:
# `pgrep -f`/cmdline matching finds the querying process itself — never
# pkill/pgrep by name here). This machine has a live Hyprland desktop on
# wayland-1 and this script must not be able to touch it even by accident:
# its own socket name, its own pidfile, its own scratch dirs under
# build/rig/. No sudo anywhere (global constraint).

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"

RIG_DIR="${REPO_ROOT}/build/rig"
CERTS_DIR="${RIG_DIR}/certs"
CERT_FILE="${CERTS_DIR}/rig.crt"
KEY_FILE="${CERTS_DIR}/rig.key"
PID_FILE="${RIG_DIR}/weston.pid"
LOG_FILE="${RIG_DIR}/weston.log"
MODE_FILE="${RIG_DIR}/mode"
SOCKET_NAME="wsl-parity-0"
RDP_ADDRESS="127.0.0.1"
RDP_PORT="33890"

log() { echo "[rig] $*" >&2; }
err() { echo "[rig] ERROR: $*" >&2; }

usage() {
  echo "Usage: $(basename -- "$0") start [--rdp] [--width N] [--height N] | stop | status" >&2
  exit 1
}

# ---------------------------------------------------------------------------
# Prerequisites (Step 1: fail fast with an install hint rather than a raw
# "command not found" three layers down)
# ---------------------------------------------------------------------------

check_prereqs() {
  local missing=0
  if ! command -v weston >/dev/null 2>&1; then
    err "weston not found on PATH"
    missing=1
  fi
  if [[ ! -f /usr/lib64/libweston-14/headless-backend.so ]]; then
    err "weston headless backend not found at /usr/lib64/libweston-14/headless-backend.so"
    missing=1
  fi
  if [[ ! -f /usr/lib64/libweston-14/rdp-backend.so ]]; then
    err "weston rdp backend not found at /usr/lib64/libweston-14/rdp-backend.so"
    missing=1
  fi
  if ! command -v xfreerdp >/dev/null 2>&1; then
    err "xfreerdp not found on PATH"
    missing=1
  fi
  if [[ "${missing}" -eq 1 ]]; then
    err "install the missing packages: sudo dnf install weston freerdp"
    exit 1
  fi
}

require_runtime_dir() {
  [[ -n "${XDG_RUNTIME_DIR:-}" ]] || { err "XDG_RUNTIME_DIR is not set"; exit 1; }
  [[ -d "${XDG_RUNTIME_DIR}" ]] || { err "XDG_RUNTIME_DIR (${XDG_RUNTIME_DIR}) does not exist"; exit 1; }
}

# ---------------------------------------------------------------------------
# RDP certs — generated once into build/rig/certs/, reused after that.
# winpr-makecert's trailing positional argument sets the output basename
# (verified: `winpr-makecert ... -path DIR NAME` writes DIR/NAME.crt and
# DIR/NAME.key; without it, it names the files after the -n CN string
# instead, e.g. "CN=....crt", which is uglier but not wrong — we just prefer
# the clean name).
# ---------------------------------------------------------------------------

ensure_certs() {
  [[ -f "${CERT_FILE}" && -f "${KEY_FILE}" ]] && return 0
  mkdir -p -- "${CERTS_DIR}"
  log "generating self-signed RDP TLS cert into ${CERTS_DIR} (one-time)"
  if command -v winpr-makecert >/dev/null 2>&1; then
    if ! winpr-makecert -silent -n "CN=wsl-desktop-parity-rig" -path "${CERTS_DIR}" -y 5 rig \
        >"${RIG_DIR}/makecert.log" 2>&1; then
      err "winpr-makecert failed — see ${RIG_DIR}/makecert.log"
      exit 1
    fi
  elif command -v openssl >/dev/null 2>&1; then
    log "winpr-makecert not found, falling back to openssl"
    if ! openssl req -x509 -newkey rsa:2048 -nodes -days 1825 \
        -subj "/CN=wsl-desktop-parity-rig" \
        -keyout "${KEY_FILE}" -out "${CERT_FILE}" \
        >"${RIG_DIR}/makecert.log" 2>&1; then
      err "openssl cert generation failed — see ${RIG_DIR}/makecert.log"
      exit 1
    fi
  else
    err "neither winpr-makecert nor openssl found — cannot generate an RDP TLS cert"
    exit 1
  fi
  [[ -f "${CERT_FILE}" && -f "${KEY_FILE}" ]] \
    || { err "cert generation did not produce ${CERT_FILE} / ${KEY_FILE}"; exit 1; }

  # Neither generator above restricts permissions itself (winpr-makecert
  # writes 644 under this umask; openssl's -keyout does the same) — the
  # private key must not be world-readable regardless of which path made
  # it, so this is a single post-check covering both.
  chmod 600 -- "${KEY_FILE}"
}

# ---------------------------------------------------------------------------
# pidfile-anchored process management
# ---------------------------------------------------------------------------

# rig_pid — prints the live weston pid and returns 0, or returns 1 if not
# running. Checks both liveness (kill -0) and identity (comm == "weston"):
# a bare pid match risks a recycled pid pointing at some unrelated process
# if weston ever died without going through do_stop (the same class of
# trap-5 risk as name-based pgrep, just one step removed).
rig_pid() {
  [[ -f "${PID_FILE}" ]] || return 1
  local pid
  pid="$(cat -- "${PID_FILE}")"
  [[ "${pid}" =~ ^[0-9]+$ ]] || return 1
  kill -0 "${pid}" 2>/dev/null || return 1
  [[ "$(ps -o comm= -p "${pid}" 2>/dev/null)" == "weston" ]] || return 1
  printf '%s' "${pid}"
}

do_status() {
  local pid
  if pid="$(rig_pid)"; then
    local mode="unknown"
    [[ -f "${MODE_FILE}" ]] && mode="$(cat -- "${MODE_FILE}")"
    if [[ -S "${XDG_RUNTIME_DIR}/${SOCKET_NAME}" ]]; then
      log "running: pid=${pid} mode=${mode} socket=${XDG_RUNTIME_DIR}/${SOCKET_NAME}"
      exit 0
    fi
    err "pid ${pid} alive but socket ${XDG_RUNTIME_DIR}/${SOCKET_NAME} missing"
    exit 1
  fi
  log "not running"
  exit 1
}

do_stop() {
  local pid
  if ! pid="$(rig_pid)"; then
    log "not running (no live pid in ${PID_FILE})"
    rm -f -- "${PID_FILE}" "${MODE_FILE}"
    return 0
  fi

  log "stopping weston (pid=${pid})"
  kill -TERM "${pid}" 2>/dev/null || true

  local waited=0
  while kill -0 "${pid}" 2>/dev/null; do
    sleep 0.2
    waited=$((waited + 1))
    if [[ "${waited}" -ge 50 ]]; then # ~10s
      err "weston (pid=${pid}) did not exit after TERM, sending KILL"
      kill -KILL "${pid}" 2>/dev/null || true
      break
    fi
  done

  rm -f -- "${PID_FILE}" "${MODE_FILE}"

  if [[ -S "${XDG_RUNTIME_DIR}/${SOCKET_NAME}" ]]; then
    err "socket ${XDG_RUNTIME_DIR}/${SOCKET_NAME} still present after stop"
    exit 1
  fi
  log "stopped"
}

do_start() {
  local rdp_mode="$1" width="$2" height="$3"

  require_runtime_dir
  check_prereqs

  local existing
  if existing="$(rig_pid)"; then
    err "already running (pid=${existing}) — stop it first"
    exit 1
  fi
  if [[ -S "${XDG_RUNTIME_DIR}/${SOCKET_NAME}" ]]; then
    err "stale socket ${XDG_RUNTIME_DIR}/${SOCKET_NAME} with no matching pidfile — remove it or investigate before starting"
    exit 1
  fi

  mkdir -p -- "${RIG_DIR}"

  local -a cmd=(weston --socket="${SOCKET_NAME}" --renderer=pixman
    --idle-time=0 --no-config --log="${LOG_FILE}")

  if [[ "${rdp_mode}" -eq 1 ]]; then
    ensure_certs
    cmd+=(--backend=rdp --address="${RDP_ADDRESS}" --port="${RDP_PORT}"
      --rdp-tls-cert="${CERT_FILE}" --rdp-tls-key="${KEY_FILE}"
      --width="${width}" --height="${height}")
    log "starting weston (rdp backend) — socket=${SOCKET_NAME} listen=${RDP_ADDRESS}:${RDP_PORT} size=${width}x${height}"
  else
    cmd+=(--backend=headless --width="${width}" --height="${height}")
    log "starting weston (headless backend) — socket=${SOCKET_NAME} size=${width}x${height}"
  fi

  : >"${LOG_FILE}"
  # setsid (no --fork, confirmed on this system's util-linux build) execs
  # weston directly rather than forking a wrapper, so `$!` below is
  # weston's own pid — and weston becomes its own session leader, immune to
  # SIGHUP once this script's own shell exits.
  setsid "${cmd[@]}" </dev/null >>"${LOG_FILE}" 2>&1 &
  local pid=$!

  local waited=0
  while [[ ! -S "${XDG_RUNTIME_DIR}/${SOCKET_NAME}" ]]; do
    if ! kill -0 "${pid}" 2>/dev/null; then
      err "weston exited during startup — see ${LOG_FILE}"
      exit 1
    fi
    sleep 0.1
    waited=$((waited + 1))
    if [[ "${waited}" -ge 100 ]]; then # 10s
      err "timed out waiting for socket ${XDG_RUNTIME_DIR}/${SOCKET_NAME} — see ${LOG_FILE}"
      kill -TERM "${pid}" 2>/dev/null || true
      exit 1
    fi
  done

  echo "${pid}" >"${PID_FILE}"
  if [[ "${rdp_mode}" -eq 1 ]]; then echo "rdp" >"${MODE_FILE}"; else echo "headless" >"${MODE_FILE}"; fi
  log "started: pid=${pid} socket=${XDG_RUNTIME_DIR}/${SOCKET_NAME}"
}

main() {
  [[ $# -ge 1 ]] || usage
  local action="$1"
  shift

  case "${action}" in
    start)
      local rdp_mode=0 width=1920 height=1080
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --rdp)
            rdp_mode=1
            shift
            ;;
          --width)
            [[ $# -ge 2 && "$2" =~ ^[0-9]+$ ]] || usage
            width="$2"
            shift 2
            ;;
          --height)
            [[ $# -ge 2 && "$2" =~ ^[0-9]+$ ]] || usage
            height="$2"
            shift 2
            ;;
          *) usage ;;
        esac
      done
      do_start "${rdp_mode}" "${width}" "${height}"
      ;;
    stop)
      [[ $# -eq 0 ]] || usage
      do_stop
      ;;
    status)
      [[ $# -eq 0 ]] || usage
      do_status
      ;;
    *) usage ;;
  esac
}

main "$@"
