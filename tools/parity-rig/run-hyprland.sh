#!/usr/bin/env bash
set -euo pipefail

# run-hyprland.sh — launch the built Hyprland ($PREFIX/bin/Hyprland) nested
# on the parity rig's socket, with the WSLg-shaped diagnostic env, against a
# scratch HOME regenerated fresh on every run. Never touches the real
# ~/.config.
#
# Usage: run-hyprland.sh [--log <file>] [--timeout <secs>] [--drm-devices <spec>] [--no-force-shm]
#   --log <file>          capture Hyprland's stdout+stderr here (default:
#                         build/rig/hyprland.log). Hyprland's own runtime-dir
#                         log is copied alongside it as <file>.hypr.log before
#                         the sweep below deletes the runtime dir.
#   --timeout <secs>      how long to let it run before TERM (default 10)
#   --drm-devices <spec>  set AQ_DRM_DEVICES to this colon-separated device
#                         list. Default is to unset it: that is the A1
#                         allocator-less baseline, and this machine's card1 is
#                         not a usable fallback (global-constraints.md).
#   --no-force-shm         don't set AQ_FORCE_SHM=1 — exercises the real WSLg
#                         production path instead, where shm presentation is
#                         reached by auto-detection (host advertises no usable
#                         dmabuf) rather than the diagnostic override. Default
#                         (flag absent) keeps AQ_FORCE_SHM=1, as every prior
#                         task's rig runs relied on.
#
# Exit code is `timeout`'s: 124 means Hyprland was still running at the
# timeout ("survived"); anything else (e.g. 134 = killed by SIGABRT) is how
# it died. See docs/parity-rig.md for the recorded unpatched baseline.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"

RIG_DIR="${REPO_ROOT}/build/rig"
SCRATCH_HOME="${RIG_DIR}/home"
SOCKET_NAME="wsl-parity-0"
RUN_TIMEOUT_SECS=10

log() { echo "[run-hyprland] $*" >&2; }
err() { echo "[run-hyprland] ERROR: $*" >&2; }

usage() {
  echo "Usage: $(basename -- "$0") [--log <file>] [--timeout <secs>] [--drm-devices <spec>] [--no-force-shm]" >&2
  exit 1
}

# generate_scratch_config <config_file> — trap 3 (docs/traps.md): hyprlang
# silently drops a one-line `block { key = val }` (no config error, the
# option just stays unset) — every block below is multi-line. No monitor
# rule (headless has no real display to match against) and the startup logo
# disabled, per the brief.
#
# enable_stdout_logs mirrors Hyprland's log to stdout, which is what --log
# captures. Aquamarine logs through Hyprland's logger (Compositor.cpp hands
# CBackend a CLoggerConnection named "aquamarine"), so without this the
# backend's own debug lines are only ever visible in the runtime-dir log.
generate_scratch_config() {
  local config_file="$1"
  rm -rf -- "${SCRATCH_HOME}"
  mkdir -p -- "$(dirname -- "${config_file}")"
  cat >"${config_file}" <<'EOF'
debug {
    disable_logs = false
    enable_stdout_logs = true
}

misc {
    disable_hyprland_logo = true
}
EOF
}

# Hyprland creates $XDG_RUNTIME_DIR/hypr/<hash> itself, keyed off
# XDG_RUNTIME_DIR (not HOME) — so it lands in the REAL runtime dir even
# though everything else about this run is scratch-homed. snapshot/sweep
# bracket the run so only directories THIS run created get removed, never
# anything that predates it (e.g. the live wayland-1 session's own hypr
# runtime dir).
snapshot_hypr_runtime_dirs() {
  local hypr_dir="${XDG_RUNTIME_DIR}/hypr"
  [[ -d "${hypr_dir}" ]] || return 0
  find "${hypr_dir}" -mindepth 1 -maxdepth 1 -print
}

# Rescue the runtime-dir log before the sweep deletes it. Hyprland writes its
# full log (including every aquamarine line, at DEBUG) there regardless of
# enable_stdout_logs, and it is the only copy that survives a crash during
# early startup, before stdout logging is turned on.
rescue_hypr_runtime_logs() {
  local before="$1" log_target="$2" hypr_dir="${XDG_RUNTIME_DIR}/hypr" d f
  [[ -d "${hypr_dir}" ]] || return 0
  while IFS= read -r d; do
    [[ -n "${d}" ]] || continue
    grep -qxF "${d}" <<<"${before}" && continue
    for f in "${d}"/hyprland.log "${d}"/hyprlandd.log; do
      # -s, not -f: with enable_stdout_logs the runtime copy is often an
      # empty placeholder, and an empty rescue file is just confusing.
      [[ -s "${f}" ]] || continue
      cp -- "${f}" "${log_target}.hypr.log"
      log "runtime log saved: ${log_target}.hypr.log"
    done
  done < <(find "${hypr_dir}" -mindepth 1 -maxdepth 1 -print)
}

sweep_new_hypr_runtime_dirs() {
  local before="$1" hypr_dir="${XDG_RUNTIME_DIR}/hypr" d
  [[ -d "${hypr_dir}" ]] || return 0
  while IFS= read -r d; do
    [[ -n "${d}" ]] || continue
    grep -qxF "${d}" <<<"${before}" && continue
    log "cleaning up runtime dir left by this run: ${d}"
    rm -rf -- "${d}"
  done < <(find "${hypr_dir}" -mindepth 1 -maxdepth 1 -print)
}

main() {
  local log_target="${RIG_DIR}/hyprland.log"
  local run_timeout="${RUN_TIMEOUT_SECS}"
  local drm_devices=""
  local force_shm=1
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --log)
        [[ $# -ge 2 ]] || usage
        log_target="$2"
        shift 2
        ;;
      --timeout)
        [[ $# -ge 2 ]] || usage
        [[ "$2" =~ ^[0-9]+$ ]] || { err "--timeout wants whole seconds, got '$2'"; exit 1; }
        run_timeout="$2"
        shift 2
        ;;
      --drm-devices)
        [[ $# -ge 2 ]] || usage
        drm_devices="$2"
        shift 2
        ;;
      --no-force-shm)
        force_shm=0
        shift
        ;;
      *) usage ;;
    esac
  done

  [[ -n "${XDG_RUNTIME_DIR:-}" ]] || { err "XDG_RUNTIME_DIR is not set"; exit 1; }
  [[ -S "${XDG_RUNTIME_DIR}/${SOCKET_NAME}" ]] || {
    err "rig socket ${XDG_RUNTIME_DIR}/${SOCKET_NAME} not found — start it first: tools/parity-rig/rig.sh start"
    exit 1
  }

  # shellcheck source=adapters/hyprland/scripts/env.sh
  source "${REPO_ROOT}/adapters/hyprland/scripts/env.sh"
  [[ -x "${PREFIX}/bin/Hyprland" ]] || {
    err "${PREFIX}/bin/Hyprland not found — build it first (adapters/hyprland/scripts/build-stack.sh)"
    exit 1
  }

  local config_file="${SCRATCH_HOME}/.config/hypr/hyprland.conf"
  generate_scratch_config "${config_file}"
  mkdir -p -- "$(dirname -- "${log_target}")"

  local before
  before="$(snapshot_hypr_runtime_dirs)"

  log "launching Hyprland (timeout ${run_timeout}s) — log: ${log_target}"
  [[ -n "${drm_devices}" ]] && log "AQ_DRM_DEVICES=${drm_devices}"
  [[ "${force_shm}" -eq 0 ]] && log "AQ_FORCE_SHM unset — auto-detect path"

  # HOME/XDG_CONFIG_HOME are the scratch home (never the real ~/.config;
  # --config is also passed explicitly as a second, redundant guarantee of
  # the same thing). XDG_RUNTIME_DIR is inherited as-is on purpose — that's
  # where Wayland sockets live, including the rig's own. AQ_* are the
  # WSLg-shaped diagnostic env this rig exists to reproduce.
  # AQ_DRM_DEVICES is unset unless --drm-devices names one: unset is the A1
  # allocator-less baseline, and this machine's card1 is not a usable
  # fallback (global-constraints.md).
  #
  # LIBGL_ALWAYS_SOFTWARE only goes with the unset case. It exists to keep
  # this machine's real GPU out of a run that has no render device anyway.
  # Once --drm-devices names one, forcing it is actively wrong: Hyprland
  # takes EGL's EXT_platform_device path with that node, and libEGL then
  # refuses ("Not allowed to force software rendering when API explicitly
  # selects a hardware device") and the compositor dies before it renders.
  # Nothing about WSLg parity is lost — WSLg's own d3d12 is a real device to
  # Mesa too, and what this rig reproduces is the host compositor's missing
  # dmabuf global, not the absence of a GPU.
  #
  # XKB_CONFIG_ROOT: libxkbcommon is built into build/prefix, so it looks
  # for keymap data under $PREFIX/share/X11/xkb, which bootstrap-deps.sh has
  # no reason to populate. Without a keymap Hyprland aborts as soon as it
  # sets one up. Point it at the system data (read-only, no sudo).
  local status
  if (
    if [[ -n "${drm_devices}" ]]; then
      export AQ_DRM_DEVICES="${drm_devices}"
    else
      unset AQ_DRM_DEVICES
      export LIBGL_ALWAYS_SOFTWARE=1
    fi
    if [[ -z "${XKB_CONFIG_ROOT:-}" && -d /usr/share/X11/xkb ]]; then
      export XKB_CONFIG_ROOT=/usr/share/X11/xkb
    fi
    export HOME="${SCRATCH_HOME}"
    export XDG_CONFIG_HOME="${SCRATCH_HOME}/.config"
    export WAYLAND_DISPLAY="${SOCKET_NAME}"
    export AQ_NO_KMS_REQUIREMENT=1
    if [[ "${force_shm}" -eq 1 ]]; then
      export AQ_FORCE_SHM=1
    fi
    exec timeout --signal=TERM --kill-after=5 "${run_timeout}" \
      "${PREFIX}/bin/Hyprland" --config "${config_file}"
  ) >"${log_target}" 2>&1; then
    status=0
  else
    status=$?
  fi

  rescue_hypr_runtime_logs "${before}" "${log_target}"
  sweep_new_hypr_runtime_dirs "${before}"

  if [[ "${status}" -eq 124 ]]; then
    log "SURVIVED: still running after ${run_timeout}s (timeout sent TERM) — see ${log_target}"
  else
    log "DIED: exit status ${status} — see ${log_target}"
  fi
  exit "${status}"
}

main "$@"
