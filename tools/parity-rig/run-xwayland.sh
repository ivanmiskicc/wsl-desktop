#!/usr/bin/env bash
set -euo pipefail

# run-xwayland.sh — the x11shim family's rig runner: bring up the WHOLE
# nested stack (patched Hyprland on the parity rig, then a ROOTFUL Xwayland
# as one more client of that Hyprland) and hold it up for a bounded run so
# other processes can probe it, then tear it down in the reverse order with
# every kill identity-checked.
#
# Usage: run-xwayland.sh [--log <file>] [--timeout <secs>] [--geometry WxH]
#                        [--client <cmd>] [--host <wayland-display>]
#                        [--drm-devices <spec>] [--host-xwayland enabled|disabled]
#
#   --log <file>       Hyprland's stdout+stderr (default build/rig/x11shim.log).
#                      Four sidecars are derived from it and are where the real
#                      evidence lives:
#                        <file>.xwayland.log  Xwayland's own stderr, WAYLAND_DEBUG=1
#                        <file>.displayfd     what -displayfd wrote (the display number)
#                        <file>.client.log    the --client stimulus' output
#                        <file>.state         KEY=VALUE facts about the live stack
#                      <file>.hypr.log is rescued from the runtime dir as usual.
#   --timeout <secs>   how long to hold the stack up before tearing it down
#                      (default 30 — the thesis floor).
#   --geometry WxH     pass `-geometry WxH` instead of `-fullscreen`.
#   --client <cmd>     shell command to run as an X11 client of THIS server,
#                      once it is up. Spawned with WAYLAND_DEBUG and
#                      WAYLAND_DISPLAY stripped (see below).
#   --host <display>   attach to an already-running Wayland host on that
#                      socket instead of launching Hyprland. Refuses wayland-1.
#   --drm-devices      AQ_DRM_DEVICES for the Hyprland we launch. Default is
#                      /dev/dri/renderD128 — e2e.sh's main-pass shape. The
#                      literal `none` reproduces run-hyprland.sh's A1
#                      allocator-less baseline instead, which is MEASURED not
#                      to work here: with AQ_DRM_DEVICES unset, aquamarine
#                      refuses with "Wayland backend cannot start: shm
#                      presentation still needs a render device, name one in
#                      AQ_DRM_DEVICES" and Hyprland aborts before it ever
#                      binds a socket (task2-evidence/03-hyprland-allocator
#                      less-cannot-start.txt). That baseline is documented for
#                      a compositor with no clients; a host that must serve
#                      one needs the render node.
#   --host-xwayland    whether the Hyprland we launch spawns its OWN rootless
#                      Xwayland (patch 0003). Default `enabled` = what a real
#                      install runs; see the identity note below.
#
# EXIT CONTRACT, copied from run-sway.sh and extended by one code:
#   124 SURVIVED       — the rootful Xwayland was still running, and still
#                        identity-checked, at the timeout instant. A claim
#                        about that ONE instant, nothing after it.
#   125 IDENTITY-LOST  — the pid we were tracking stopped identity-checking
#                        right BEFORE this run's TERM would have been sent:
#                        we refuse to signal it AND refuse to call it
#                        SURVIVED. A later identity-check failure, after TERM
#                        was already sent to a verified pid, does NOT
#                        downgrade a 124 — SURVIVED was already true at the
#                        timeout instant and nothing afterward unmakes it;
#                        that case is logged and the KILL is skipped.
#   126 X0-HYGIENE-VIOLATION — /tmp/.X11-unix/X0's inode+mtime changed across
#                        this run. That is a law of this family (the real
#                        socket directory holds this machine's LIVE X0 and
#                        gdm's X1024/X1025), and a violation must not be
#                        loseable behind a green run, so it overrides the
#                        outcome code. The SURVIVED/DIED line is still printed
#                        immediately before, so nothing is hidden.
#   *   DIED           — Xwayland's own exit status.
#
# IDENTITY LAW, with this family's twist: `/proc/<pid>/exe` is NOT a
# sufficient discriminator here. Our patched Hyprland spawns its OWN rootless
# /usr/bin/Xwayland (adapters/hyprland/patches/hyprland/0003-feat-xwayland-
# spawn-Xwayland-with-shm-unconditionall.patch), and this machine's live
# desktop is running a third one — three processes, one exe path. Identity is
# therefore the conjunction of: the pid we forked ourselves (a backgrounded
# subshell that `exec`s, so `$!` IS the server's own pid — docs/traps.md #12,
# no `timeout` wrapper anywhere near it), AND exe realpath, AND our own
# per-run `-auth <file>` token in /proc/<pid>/cmdline, AND the ABSENCE of
# `-rootless`. Never `pgrep -x Xwayland` for anything that kills (trap 5).
#   The plan's wording asks for "a cmdline display token"; there isn't one to
# match, by construction — the display number is chosen by -displayfd and
# never appears in our argv. The per-run auth-file path plays that role: it is
# unique to this invocation, and Hyprland's own Xwayland has no -auth at all.
#
# ARGV IS A LAW (plan §Global Constraints): exactly
#   -displayfd <fd> -shm -noreset (-fullscreen | -geometry WxH) -auth <file>
# Never `-rootful` (not a flag — `Xwayland -rootful` exits 1, task1-evidence),
# never `-ac` (disabling access control to dodge a cookie problem is a
# security regression, not a fix), never `-glamor` (v2, and incompatible with
# -shm anyway).
#
# THE DISPLAY NUMBER IS `-displayfd`'s TO CHOOSE HERE, AND THAT IS DELIBERATE
# — the one place this family's own law is knowingly not applied. The SHIPPED
# launcher (integration/launcher/xwayland-wsl) does the opposite: it scans
# /proc/net/unix for a genuinely free number, passes `:<N>` explicitly, and
# asserts after startup that the socket is its own, because "free" to
# `-displayfd` means free-BY-BIND. A rootful Xwayland writes no lock file and
# Xtrans unlinks an existing pathname socket before binding its own, so a
# number that merely looks free can be taken from a live server with no error
# on either side (docs/traps.md #18).
#   This runner keeps the unguarded shape because it is the rig instrument
# that MEASURED that mechanism: the transcript in task2-evidence/60-display-
# number-forensics.txt is this script's own server (`-displayfd 1 -shm
# -noreset -fullscreen`) holding :1 alongside the host Hyprland's rootless
# one. A runner that could not take a display could not have shown that a
# launcher must refuse to.
#   What bounds the risk is not the number but the X0 law: /tmp/.X11-unix/X0
# — this machine's LIVE desktop — is fingerprinted before and after every run
# and any change exits 126, overriding the outcome code (above). Everything
# else in that directory belongs to servers the rig started. Observed on this
# box, from the servers' own stderr: an abstract-socket-protected display is
# already refused at bind time ("server already running"), which is why the
# scan moves past :0 rather than through it.
#
# AUTH, and why the cookie is added twice: the display number is not known
# until AFTER the server is up, but the server loads its -auth file at
# startup. That is not the deadlock it looks like — the X server's
# LoadAuthorization() keys nothing off the display field; it adds every
# entry whose PROTOCOL name it recognises. So the file is created with the
# cookie under a placeholder display (what the server loads), and the SAME
# cookie is added again under `:<N>` once -displayfd reports N (what libXau
# on the client side looks up, which does key off the display). Both halves
# of that are measured in task2-evidence, including a wrong-cookie control
# proving the server actually enforces the cookie.
#
# WAYLAND_DEBUG is set for Xwayland ONLY — never for Hyprland, and explicitly
# stripped from any --client. Hyprland's own rootless Xwayland is its child
# and would inherit both the variable and Hyprland's stderr, interleaving a
# second wire stream into a log whose attach count is the thesis (the Task
# 3/5 lesson from the sway family, one compositor over).
#
# LD_LIBRARY_PATH: env.sh puts $PREFIX/lib64 ahead of the system, and that
# prefix contains our own libxkbcommon build. The stock /usr/bin/Xwayland
# links libxkbcommon; letting it load ours would silently substitute a
# different library into the binary whose behavior this run is measuring. The
# pre-env.sh PATH/LD_LIBRARY_PATH are captured below and restored for the
# Xwayland process and for every stimulus client.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"

# Captured BEFORE env.sh is sourced — see the LD_LIBRARY_PATH note above.
ORIG_PATH="${PATH}"
ORIG_LD_LIBRARY_PATH="${LD_LIBRARY_PATH:-}"

RIG_DIR="${REPO_ROOT}/build/rig"
SCRATCH_HOME="${RIG_DIR}/x11shim-home"
SOCKET_NAME="wsl-parity-0"
RUN_TIMEOUT_SECS=30
KILL_AFTER_SECS=5
X11_SOCKET_DIR="/tmp/.X11-unix"
XWAYLAND_BIN="${WSLDESK_TEST_XWAYLAND:-/usr/bin/Xwayland}"
XWAYLAND_REAL=""
AUTH_FILE=""
DISPLAY_NUM=""

log() { echo "[run-xwayland] $*" >&2; }
err() { echo "[run-xwayland] ERROR: $*" >&2; }

usage() {
  echo "Usage: $(basename -- "$0") [--log <file>] [--timeout <secs>] [--geometry WxH] [--client <cmd>] [--host <wayland-display>] [--drm-devices <spec>] [--host-xwayland enabled|disabled]" >&2
  exit 1
}

# ---------------------------------------------------------------------------
# Identity
# ---------------------------------------------------------------------------

# cmdline_of <pid> — /proc/<pid>/cmdline as a space-delimited string with a
# leading AND trailing space, so callers can match whole arguments with
# " -flag " patterns and never half-match a longer flag.
cmdline_of() {
  local pid="$1" raw
  raw="$(tr '\0' ' ' <"/proc/${pid}/cmdline" 2>/dev/null || true)"
  printf ' %s ' "${raw}"
}

is_our_hyprland() {
  local pid="$1" exe
  [[ -n "${pid}" ]] || return 1
  exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"
  [[ -n "${exe}" && "${exe}" == "${PREFIX}/bin/Hyprland" ]]
}

# is_our_xwayland <pid> — the four-way conjunction described in the header.
# Re-evaluated right before any signal, never trusted from discovery time.
is_our_xwayland() {
  local pid="$1" exe cmd
  [[ -n "${pid}" && -n "${AUTH_FILE}" && -n "${XWAYLAND_REAL}" ]] || return 1
  exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"
  [[ -n "${exe}" && "${exe}" == "${XWAYLAND_REAL}" ]] || return 1
  cmd="$(cmdline_of "${pid}")"
  [[ "${cmd}" == *" -displayfd "* ]] || return 1
  [[ "${cmd}" == *" -auth ${AUTH_FILE} "* ]] || return 1
  [[ "${cmd}" != *" -rootless "* ]] || return 1
  return 0
}

# is_host_xwayland <pid> — the OTHER Xwayland: the rootless one our own
# Hyprland forked (patch 0003). Same exe, opposite answer. Identified
# positively (has -rootless, parented by the Hyprland we launched), never
# just as "not ours", so this script can report it rather than guess.
is_host_xwayland() {
  local pid="$1" exe cmd ppid
  [[ -n "${pid}" && -n "${XWAYLAND_REAL}" ]] || return 1
  exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"
  [[ -n "${exe}" && "${exe}" == "${XWAYLAND_REAL}" ]] || return 1
  cmd="$(cmdline_of "${pid}")"
  [[ "${cmd}" == *" -rootless "* ]] || return 1
  ppid="$(awk '{print $4}' "/proc/${pid}/stat" 2>/dev/null || true)"
  [[ -n "${HYPR_PID}" && "${ppid}" == "${HYPR_PID}" ]]
}

# ---------------------------------------------------------------------------
# /tmp/.X11-unix hygiene. The real directory, shared with this machine's live
# X0 and gdm's X1024/X1025 — nothing in here is ever removed by name or by
# guess.
# ---------------------------------------------------------------------------

x0_fingerprint() {
  stat -c 'X0 inode=%i mtime=%Y size=%s mode=%f uid=%u' "${X11_SOCKET_DIR}/X0" 2>&1 || true
}

x_socket_listing() {
  find "${X11_SOCKET_DIR}" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null | sort || true
}

# remove_own_x_socket <display-number> <server-pid> — delete the socket and
# lock this run created, and ONLY if the lock file still names our own server
# pid (the X server writes its pid into /tmp/.X<N>-lock). A clean Xwayland
# shutdown removes both itself; this is the backstop, and it refuses to act
# on a display number that something else has since claimed.
remove_own_x_socket() {
  local n="$1" pid="$2" lockpid=""
  [[ -n "${n}" ]] || return 0
  local lock="/tmp/.X${n}-lock" sock="${X11_SOCKET_DIR}/X${n}"
  if [[ -e "${lock}" ]]; then
    lockpid="$(tr -d ' \n' <"${lock}" 2>/dev/null || true)"
    if [[ "${lockpid}" != "${pid}" ]]; then
      err "leaving ${lock} alone: it names pid ${lockpid:-<unreadable>}, not our server (${pid}) — another X server has claimed display :${n}"
      return 0
    fi
    log "removing our own leftover ${lock} (names our pid ${pid})"
    rm -f -- "${lock}"
  fi
  if [[ -S "${sock}" ]]; then
    log "removing our own leftover ${sock}"
    rm -f -- "${sock}"
  fi
}

# ---------------------------------------------------------------------------
# Hyprland scratch config + runtime-dir discipline (run-hyprland.sh's shape;
# see that script for the fuller rationale). Multi-line blocks only — trap 3.
# ---------------------------------------------------------------------------

generate_scratch_config() {
  local config_file="$1" host_xwayland="$2" enabled="true"
  [[ "${host_xwayland}" == "enabled" ]] || enabled="false"
  rm -rf -- "${SCRATCH_HOME}"
  mkdir -p -- "$(dirname -- "${config_file}")"
  cat >"${config_file}" <<EOF
debug {
    disable_logs = false
    enable_stdout_logs = true
}

misc {
    disable_hyprland_logo = true
    disable_hyprland_guiutils_check = true
    disable_watchdog_warning = true
}

xwayland {
    enabled = ${enabled}
}
EOF
}

HYPR_RUNTIME_DIR="${XDG_RUNTIME_DIR:-}/hypr"
HYPR_BEFORE=""
HYPR_SNAPSHOT_TAKEN=0

snapshot_hypr_runtime_dirs() {
  HYPR_BEFORE="$(find "${HYPR_RUNTIME_DIR}" -mindepth 1 -maxdepth 1 -print 2>/dev/null | sort || true)"
  HYPR_SNAPSHOT_TAKEN=1
}

# rescue_and_sweep_hypr_runtime_dirs <log target> — remove only the runtime
# directories that appeared after snapshot_hypr_runtime_dirs ran. The
# snapshot guard is load-bearing, not defensive decoration: without a
# snapshot every existing directory looks new, including the LIVE desktop
# session's own, and this function would delete it. It refuses instead.
rescue_and_sweep_hypr_runtime_dirs() {
  local log_target="$1" d f
  [[ "${HYPR_SNAPSHOT_TAKEN}" -eq 1 ]] || return 0
  [[ -d "${HYPR_RUNTIME_DIR}" ]] || return 0
  while IFS= read -r d; do
    [[ -n "${d}" ]] || continue
    grep -qxF "${d}" <<<"${HYPR_BEFORE}" && continue
    for f in "${d}/hyprland.log" "${d}/hyprlandd.log"; do
      [[ -s "${f}" ]] || continue
      cp -- "${f}" "${log_target}.hypr.log" 2>/dev/null || true
      log "runtime log saved: ${log_target}.hypr.log"
    done
    log "cleaning up runtime dir left by this run: ${d}"
    rm -rf -- "${d}"
  done < <(find "${HYPR_RUNTIME_DIR}" -mindepth 1 -maxdepth 1 -print 2>/dev/null)
}

# ---------------------------------------------------------------------------
# Emergency cleanup — nothing this script started outlives it, even on an
# unexpected abort, and nothing it did not start is ever signalled. No-op on
# the happy path (the pids are cleared before a normal exit).
# ---------------------------------------------------------------------------

HYPR_PID=""
XW_PID=""
CLIENT_PID=""
CLIENT_EXE=""
STATE_FILE=""
LOG_TARGET=""

emergency_cleanup() {
  local ec=$?
  if [[ -n "${CLIENT_PID}" ]] && kill -0 "${CLIENT_PID}" 2>/dev/null \
    && [[ -n "${CLIENT_EXE}" && "$(readlink -f "/proc/${CLIENT_PID}/exe" 2>/dev/null || true)" == "${CLIENT_EXE}" ]]; then
    err "emergency cleanup: killing leftover stimulus client pid=${CLIENT_PID}"
    kill -9 "${CLIENT_PID}" 2>/dev/null || true
  fi
  if [[ -n "${XW_PID}" ]] && is_our_xwayland "${XW_PID}" && kill -0 "${XW_PID}" 2>/dev/null; then
    err "emergency cleanup: killing leftover Xwayland pid=${XW_PID}"
    kill -9 "${XW_PID}" 2>/dev/null || true
  fi
  if [[ -n "${HYPR_PID}" ]] && is_our_hyprland "${HYPR_PID}" && kill -0 "${HYPR_PID}" 2>/dev/null; then
    err "emergency cleanup: killing leftover Hyprland pid=${HYPR_PID}"
    kill -9 "${HYPR_PID}" 2>/dev/null || true
  fi
  [[ -n "${STATE_FILE}" ]] && rm -f -- "${STATE_FILE}"
  # The runtime dir this run's Hyprland created must go even on an early
  # failure exit — the happy path sweeps in teardown_host, but the
  # "Hyprland died during startup" paths reach `exit 1` before ever getting
  # there and used to leave a $XDG_RUNTIME_DIR/hypr/<sig> directory behind
  # (found by the Task 2 leftover sweep: the crashed allocator-less run left
  # exactly one). Only ever dirs absent from the pre-launch snapshot.
  if [[ -n "${LOG_TARGET}" ]]; then
    rescue_and_sweep_hypr_runtime_dirs "${LOG_TARGET}" || true
  fi
  exit "${ec}"
}
trap emergency_cleanup EXIT

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------

main() {
  local log_target="${RIG_DIR}/x11shim.log"
  local run_timeout="${RUN_TIMEOUT_SECS}"
  local geometry=""
  local client_cmd=""
  local host_display=""
  local drm_devices="/dev/dri/renderD128"
  local host_xwayland="enabled"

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
      --geometry)
        [[ $# -ge 2 ]] || usage
        [[ "$2" =~ ^[0-9]+x[0-9]+$ ]] || { err "--geometry wants WxH, got '$2'"; exit 1; }
        geometry="$2"
        shift 2
        ;;
      --client)
        [[ $# -ge 2 ]] || usage
        client_cmd="$2"
        shift 2
        ;;
      --host)
        [[ $# -ge 2 ]] || usage
        host_display="$2"
        shift 2
        ;;
      --drm-devices)
        [[ $# -ge 2 ]] || usage
        drm_devices="$2"
        shift 2
        ;;
      --host-xwayland)
        [[ $# -ge 2 ]] || usage
        [[ "$2" == "enabled" || "$2" == "disabled" ]] || { err "--host-xwayland wants enabled|disabled, got '$2'"; exit 1; }
        host_xwayland="$2"
        shift 2
        ;;
      *) usage ;;
    esac
  done

  [[ -n "${XDG_RUNTIME_DIR:-}" ]] || { err "XDG_RUNTIME_DIR is not set"; exit 1; }

  # The one refusal that protects the user's live desktop. Checked for the
  # --host argument here and again for the socket we discover below, because
  # they are two different ways of arriving at the same mistake.
  if [[ "${host_display}" == "wayland-1" ]]; then
    err "refusing --host wayland-1: that is this machine's LIVE desktop session, never a rig target"
    exit 1
  fi

  [[ -x "${XWAYLAND_BIN}" ]] || { err "${XWAYLAND_BIN} not found or not executable"; exit 1; }
  XWAYLAND_REAL="$(readlink -f "${XWAYLAND_BIN}")"
  command -v xauth >/dev/null 2>&1 || { err "xauth not found on PATH — needed to write the -auth cookie"; exit 1; }

  # shellcheck source=adapters/hyprland/scripts/env.sh
  source "${REPO_ROOT}/adapters/hyprland/scripts/env.sh"

  mkdir -p -- "$(dirname -- "${log_target}")"
  LOG_TARGET="${log_target}"
  local xw_log="${log_target}.xwayland.log"
  local disp_file="${log_target}.displayfd"
  local client_log="${log_target}.client.log"
  STATE_FILE="${log_target}.state"
  : >"${log_target}"
  : >"${xw_log}"
  : >"${disp_file}"
  : >"${client_log}"
  rm -f -- "${STATE_FILE}"

  # X0 hygiene: fingerprint before anything is started.
  local x0_before x_sockets_before
  x0_before="$(x0_fingerprint)"
  x_sockets_before="$(x_socket_listing)"
  log "X0 before: ${x0_before}"

  # -------------------------------------------------------------------
  # 1. The Wayland host
  # -------------------------------------------------------------------
  local hypr_sig=""
  if [[ -n "${host_display}" ]]; then
    [[ -S "${XDG_RUNTIME_DIR}/${host_display}" ]] \
      || { err "--host socket ${XDG_RUNTIME_DIR}/${host_display} does not exist"; exit 1; }
    log "attaching to existing Wayland host: ${host_display}"
  else
    [[ -S "${XDG_RUNTIME_DIR}/${SOCKET_NAME}" ]] || {
      err "rig socket ${XDG_RUNTIME_DIR}/${SOCKET_NAME} not found — start it first: tools/parity-rig/rig.sh start"
      exit 1
    }
    [[ -x "${PREFIX}/bin/Hyprland" ]] || {
      err "${PREFIX}/bin/Hyprland not found — build it first (adapters/hyprland/scripts/build-stack.sh)"
      exit 1
    }

    local config_file="${SCRATCH_HOME}/.config/hypr/hyprland.conf"
    generate_scratch_config "${config_file}" "${host_xwayland}"
    snapshot_hypr_runtime_dirs
    local wl_before
    wl_before="$(find "${XDG_RUNTIME_DIR}" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print 2>/dev/null | sort || true)"

    log "launching Hyprland on ${SOCKET_NAME} (host xwayland ${host_xwayland}, AQ_DRM_DEVICES=${drm_devices}) — log: ${log_target}"
    # Backgrounded subshell that execs: $! IS Hyprland's own pid, no
    # `timeout` wrapper in the way (trap 12). No WAYLAND_DEBUG here on
    # purpose (header). AQ_* are run-hyprland.sh's WSLg-shaped diagnostic
    # env; the default (no AQ_DRM_DEVICES + LIBGL_ALWAYS_SOFTWARE=1) is its
    # A1 allocator-less baseline.
    # shellcheck disable=SC2030 # this subshell's env is scoped to the
    # launched compositor and never read back in the parent.
    (
      if [[ "${drm_devices}" == "none" ]]; then
        # LIBGL_ALWAYS_SOFTWARE only goes with the device-less case: with a
        # named node Hyprland takes EGL's EXT_platform_device path and libEGL
        # refuses to force software on top of it (run-hyprland.sh's comment,
        # same reasoning).
        unset AQ_DRM_DEVICES
        export LIBGL_ALWAYS_SOFTWARE=1
      else
        export AQ_DRM_DEVICES="${drm_devices}"
      fi
      if [[ -z "${XKB_CONFIG_ROOT:-}" && -d /usr/share/X11/xkb ]]; then
        export XKB_CONFIG_ROOT=/usr/share/X11/xkb
      fi
      export HOME="${SCRATCH_HOME}"
      export XDG_CONFIG_HOME="${SCRATCH_HOME}/.config"
      export WAYLAND_DISPLAY="${SOCKET_NAME}"
      export AQ_NO_KMS_REQUIREMENT=1
      export AQ_FORCE_SHM=1
      unset HYPRLAND_INSTANCE_SIGNATURE
      unset DISPLAY
      unset WAYLAND_DEBUG
      exec "${PREFIX}/bin/Hyprland" --config "${config_file}"
    ) >"${log_target}" 2>&1 &
    HYPR_PID=$!

    # Wait for the exec to land, then for the compositor's own socket and
    # runtime-dir signature to appear.
    local waited=0
    while ! is_our_hyprland "${HYPR_PID}"; do
      kill -0 "${HYPR_PID}" 2>/dev/null || break
      sleep 0.1
      waited=$((waited + 1))
      [[ "${waited}" -ge 100 ]] && break
    done
    if ! is_our_hyprland "${HYPR_PID}"; then
      err "Hyprland never reached exec (or died first) — see ${log_target}"
      exit 1
    fi

    waited=0
    local wl_new=""
    while [[ "${waited}" -lt 200 ]]; do
      wl_new="$(comm -13 <(printf '%s\n' "${wl_before}") \
        <(find "${XDG_RUNTIME_DIR}" -maxdepth 1 -name 'wayland-*' ! -name '*.lock' -print 2>/dev/null | sort))"
      [[ -n "${wl_new}" ]] && break
      kill -0 "${HYPR_PID}" 2>/dev/null || break
      sleep 0.1
      waited=$((waited + 1))
    done
    if [[ -z "${wl_new}" ]]; then
      err "Hyprland created no new wayland-* socket within 20s — see ${log_target}"
      exit 1
    fi
    host_display="$(basename -- "$(head -1 <<<"${wl_new}")")"
    if [[ "${host_display}" == "wayland-1" ]]; then
      err "resolved host socket is wayland-1 — that is this machine's LIVE desktop session. Refusing to continue and tearing down."
      exit 1
    fi
    log "Hyprland pid=${HYPR_PID} host socket=${host_display}"

    hypr_sig="$(comm -13 <(printf '%s\n' "${HYPR_BEFORE}") \
      <(find "${HYPR_RUNTIME_DIR}" -mindepth 1 -maxdepth 1 -print 2>/dev/null | sort) | head -1)"
    [[ -n "${hypr_sig}" ]] && hypr_sig="$(basename -- "${hypr_sig}")"
    log "Hyprland instance signature=${hypr_sig:-<unresolved>}"
  fi

  # -------------------------------------------------------------------
  # 2. The auth cookie (0600, under XDG_RUNTIME_DIR, before the server)
  # -------------------------------------------------------------------
  AUTH_FILE="${XDG_RUNTIME_DIR}/wsl-desktop-x11shim-$$.auth"
  local cookie
  cookie="$(od -An -tx1 -N16 /dev/urandom | tr -d ' \n')"
  rm -f -- "${AUTH_FILE}"
  (
    umask 077
    : >"${AUTH_FILE}"
  )
  chmod 600 -- "${AUTH_FILE}"
  # The placeholder display: the server ignores the display field of the
  # entries it loads (header). :9999 is deliberately a number nothing on this
  # machine can be listening on, so this entry can never authenticate a
  # client against somebody else's server.
  XAUTHORITY="${AUTH_FILE}" xauth -q -f "${AUTH_FILE}" add ":9999" MIT-MAGIC-COOKIE-1 "${cookie}"
  log "auth cookie written: ${AUTH_FILE} ($(stat -c '%a' "${AUTH_FILE}"))"

  # -------------------------------------------------------------------
  # 3. The rootful Xwayland — argv is a law
  # -------------------------------------------------------------------
  local -a xw_argv=(-displayfd 1 -shm -noreset)
  if [[ -n "${geometry}" ]]; then
    xw_argv+=(-geometry "${geometry}")
  else
    xw_argv+=(-fullscreen)
  fi
  xw_argv+=(-auth "${AUTH_FILE}")

  log "launching rootful Xwayland: ${XWAYLAND_BIN} ${xw_argv[*]}"
  # -displayfd 1 with stdout redirected to ${disp_file}: the plan's shape,
  # race-free and upstream. Xwayland's own diagnostics and the WAYLAND_DEBUG
  # wire trace go to stderr, i.e. to ${xw_log} — the two never mix.
  # PATH/LD_LIBRARY_PATH are restored to their pre-env.sh values (header).
  # DISPLAY is unset so nothing about this server's own startup can be
  # influenced by whatever display the calling shell was pointed at.
  # shellcheck disable=SC2030,SC2031 # intentional: this backgrounded
  # subshell's env is scoped to the Xwayland process it execs and is never
  # read back in the parent shell.
  (
    export PATH="${ORIG_PATH}"
    if [[ -n "${ORIG_LD_LIBRARY_PATH}" ]]; then
      export LD_LIBRARY_PATH="${ORIG_LD_LIBRARY_PATH}"
    else
      unset LD_LIBRARY_PATH
    fi
    export WAYLAND_DISPLAY="${host_display}"
    export WAYLAND_DEBUG=1
    export XAUTHORITY="${AUTH_FILE}"
    unset DISPLAY
    unset HYPRLAND_INSTANCE_SIGNATURE
    exec "${XWAYLAND_BIN}" "${xw_argv[@]}"
  ) >"${disp_file}" 2>"${xw_log}" &
  XW_PID=$!

  # Readiness AND the display number, from -displayfd only: no probe loop
  # over :1..:100, no sleep-and-hope.
  local waited=0
  while [[ "${waited}" -lt 200 ]]; do
    DISPLAY_NUM="$(grep -m1 -E '^[0-9]+$' "${disp_file}" 2>/dev/null || true)"
    [[ -n "${DISPLAY_NUM}" ]] && break
    kill -0 "${XW_PID}" 2>/dev/null || break
    sleep 0.1
    waited=$((waited + 1))
  done

  local status
  if [[ -z "${DISPLAY_NUM}" ]]; then
    err "Xwayland never reported a display number through -displayfd within ${waited}00ms — see ${xw_log}"
    if kill -0 "${XW_PID}" 2>/dev/null; then
      terminate_xwayland_now
      status=1
    else
      if wait "${XW_PID}" 2>/dev/null; then status=0; else status=$?; fi
      err "Xwayland exited with status ${status} before reporting a display"
    fi
    teardown_host "${log_target}" "${hypr_sig}"
    finish "${status}" "${x0_before}" "${x_sockets_before}" "${run_timeout}" "${log_target}"
  fi

  if ! is_our_xwayland "${XW_PID}"; then
    err "IDENTITY-LOST: pid=${XW_PID} reported display :${DISPLAY_NUM} but does not identity-check as our rootful Xwayland"
    teardown_host "${log_target}" "${hypr_sig}"
    finish 125 "${x0_before}" "${x_sockets_before}" "${run_timeout}" "${log_target}"
  fi
  log "Xwayland pid=${XW_PID} DISPLAY=:${DISPLAY_NUM}"

  # Client-side half of the cookie: libXau DOES key off the display number.
  XAUTHORITY="${AUTH_FILE}" xauth -q -f "${AUTH_FILE}" add ":${DISPLAY_NUM}" MIT-MAGIC-COOKIE-1 "${cookie}"

  # The host's own rootless Xwayland, if patch 0003 spawned one: recorded,
  # never signalled, and identified positively rather than by exclusion.
  local host_xw_pids=""
  local p
  for p in $(pgrep -x Xwayland 2>/dev/null || true); do
    if is_host_xwayland "${p}"; then
      host_xw_pids+="${p} "
    fi
  done
  [[ -n "${host_xw_pids}" ]] && log "host Hyprland's own rootless Xwayland: pid(s) ${host_xw_pids% }"

  # -------------------------------------------------------------------
  # 4. State file — how anything else probes this stack while we hold it up
  # -------------------------------------------------------------------
  {
    echo "WAYLAND_HOST=${host_display}"
    echo "HYPRLAND_PID=${HYPR_PID}"
    echo "HYPRLAND_INSTANCE_SIGNATURE=${hypr_sig}"
    echo "HYPRLAND_LOG=${log_target}"
    echo "XWAYLAND_PID=${XW_PID}"
    echo "XWAYLAND_LOG=${xw_log}"
    echo "DISPLAY=:${DISPLAY_NUM}"
    echo "XAUTHORITY=${AUTH_FILE}"
    echo "GEOMETRY_MODE=${geometry:-fullscreen}"
    echo "HOST_XWAYLAND=${host_xwayland}"
    echo "HOST_XWAYLAND_PIDS=${host_xw_pids% }"
    echo "TIMEOUT=${run_timeout}"
  } >"${STATE_FILE}"
  log "state: ${STATE_FILE}"

  # -------------------------------------------------------------------
  # 5. Optional stimulus client
  # -------------------------------------------------------------------
  if [[ -n "${client_cmd}" ]]; then
    log "spawning stimulus client on :${DISPLAY_NUM}: ${client_cmd}"
    # WAYLAND_DEBUG stripped so it cannot interleave a second wire stream
    # into anything, and WAYLAND_DISPLAY stripped so a toolkit that prefers
    # Wayland (GTK, Qt) cannot quietly become a client of HYPRLAND instead
    # of a client of the X server this run is measuring — the family's
    # silent-wrong-answer failure mode, closed at the source rather than
    # only detected afterwards.
    # shellcheck disable=SC2030,SC2031 # intentional, same as above: scoped
    # to the client process, never read back here.
    (
      export PATH="${ORIG_PATH}"
      if [[ -n "${ORIG_LD_LIBRARY_PATH}" ]]; then
        export LD_LIBRARY_PATH="${ORIG_LD_LIBRARY_PATH}"
      else
        unset LD_LIBRARY_PATH
      fi
      unset WAYLAND_DEBUG
      unset WAYLAND_DISPLAY
      unset HYPRLAND_INSTANCE_SIGNATURE
      export DISPLAY=":${DISPLAY_NUM}"
      export XAUTHORITY="${AUTH_FILE}"
      exec bash -c "exec ${client_cmd}"
    ) >"${client_log}" 2>&1 &
    CLIENT_PID=$!
    local cwait=0
    while [[ "${cwait}" -lt 50 ]]; do
      CLIENT_EXE="$(readlink -f "/proc/${CLIENT_PID}/exe" 2>/dev/null || true)"
      [[ -n "${CLIENT_EXE}" && "${CLIENT_EXE}" != *"/bash" ]] && break
      kill -0 "${CLIENT_PID}" 2>/dev/null || break
      sleep 0.1
      cwait=$((cwait + 1))
    done
    log "stimulus client pid=${CLIENT_PID} exe=${CLIENT_EXE:-<unresolved>}"
    {
      echo "CLIENT_PID=${CLIENT_PID}"
      echo "CLIENT_EXE=${CLIENT_EXE}"
      echo "CLIENT_LOG=${client_log}"
    } >>"${STATE_FILE}"
  fi

  # -------------------------------------------------------------------
  # 6. Hold it up for the run, then tear down in reverse order
  # -------------------------------------------------------------------
  local elapsed=0
  while kill -0 "${XW_PID}" 2>/dev/null && [[ "${elapsed}" -lt $((run_timeout * 5)) ]]; do
    sleep 0.2
    elapsed=$((elapsed + 1))
  done

  rm -f -- "${STATE_FILE}"
  STATE_FILE=""

  if kill -0 "${XW_PID}" 2>/dev/null; then
    if ! is_our_xwayland "${XW_PID}"; then
      # Pre-TERM identity loss: refuse the signal AND refuse to report
      # SURVIVED (run-sway.sh's fix-round-1 lesson, same shape).
      err "IDENTITY-LOST: pid=${XW_PID} no longer identity-checks as our rootful Xwayland right before this run's TERM would have been sent — refusing to signal it, and refusing to report SURVIVED"
      status=125
    else
      teardown_client
      kill -TERM "${XW_PID}" 2>/dev/null || true
      local kill_waited=0
      while kill -0 "${XW_PID}" 2>/dev/null && [[ "${kill_waited}" -lt $((KILL_AFTER_SECS * 5)) ]]; do
        sleep 0.2
        kill_waited=$((kill_waited + 1))
      done
      if kill -0 "${XW_PID}" 2>/dev/null; then
        if is_our_xwayland "${XW_PID}"; then
          kill -KILL "${XW_PID}" 2>/dev/null || true
        else
          # Post-TERM identity loss does NOT put SURVIVED in doubt: TERM was
          # only ever sent to a pid that passed the check at the timeout
          # instant, which is the whole of what SURVIVED claims. Refuse the
          # KILL rather than risk it on an unverified pid, and say so
          # (run-sway.sh's fix-round-2 lesson, same tradeoff, same cost).
          err "post-TERM identity loss: pid=${XW_PID} no longer identity-checks ${KILL_AFTER_SECS}s after a TERM that was verified sent to our own server — skipping KILL, leaving it alone. SURVIVED still stands."
        fi
      fi
      status=124
    fi
  else
    teardown_client
    if wait "${XW_PID}" 2>/dev/null; then status=0; else status=$?; fi
  fi

  teardown_host "${log_target}" "${hypr_sig}"
  finish "${status}" "${x0_before}" "${x_sockets_before}" "${run_timeout}" "${log_target}"
}

# terminate_xwayland_now — the failure-path shutdown (a server that never
# reported a display, so the run is already over). Identity-checked TERM,
# bounded wait, identity-checked KILL. The happy path does not use this: it
# has its own inline TERM so that the SURVIVED reasoning stays visible where
# the 124/125 decision is made.
terminate_xwayland_now() {
  [[ -n "${XW_PID}" ]] || return 0
  is_our_xwayland "${XW_PID}" || {
    err "not signalling pid=${XW_PID}: it does not identity-check as our rootful Xwayland"
    return 0
  }
  kill -TERM "${XW_PID}" 2>/dev/null || true
  local waited=0
  while kill -0 "${XW_PID}" 2>/dev/null && [[ "${waited}" -lt $((KILL_AFTER_SECS * 5)) ]]; do
    sleep 0.2
    waited=$((waited + 1))
  done
  if kill -0 "${XW_PID}" 2>/dev/null && is_our_xwayland "${XW_PID}"; then
    kill -KILL "${XW_PID}" 2>/dev/null || true
  fi
  wait "${XW_PID}" 2>/dev/null || true
}

# teardown_client — polite TERM first, identity re-checked against the exe
# resolved at spawn time (never by name), then KILL if it ignores TERM.
teardown_client() {
  [[ -n "${CLIENT_PID}" ]] || return 0
  local exe
  exe="$(readlink -f "/proc/${CLIENT_PID}/exe" 2>/dev/null || true)"
  if [[ -z "${exe}" || "${exe}" != "${CLIENT_EXE}" ]]; then
    [[ -n "${exe}" ]] && err "not signalling client pid=${CLIENT_PID}: exe is now '${exe}', not the '${CLIENT_EXE}' resolved at spawn"
    CLIENT_PID=""
    return 0
  fi
  kill -TERM "${CLIENT_PID}" 2>/dev/null || true
  local waited=0
  while kill -0 "${CLIENT_PID}" 2>/dev/null && [[ "${waited}" -lt 30 ]]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  if kill -0 "${CLIENT_PID}" 2>/dev/null; then
    exe="$(readlink -f "/proc/${CLIENT_PID}/exe" 2>/dev/null || true)"
    if [[ "${exe}" == "${CLIENT_EXE}" ]]; then
      kill -KILL "${CLIENT_PID}" 2>/dev/null || true
    else
      err "post-TERM identity loss on client pid=${CLIENT_PID} — skipping KILL"
    fi
  fi
  CLIENT_PID=""
}

# teardown_host — Hyprland last, and only if this script launched it.
# `hyprctl dispatch exit` is the clean path (always with an explicit -i: an
# ambient HYPRLAND_INSTANCE_SIGNATURE would silently answer from the LIVE
# desktop — trap 13); TERM to the identity-checked pid is the fallback.
teardown_host() {
  local log_target="$1" sig="$2"
  teardown_client
  [[ -n "${HYPR_PID}" ]] || return 0
  if is_our_hyprland "${HYPR_PID}" && kill -0 "${HYPR_PID}" 2>/dev/null; then
    if [[ -n "${sig}" ]] && [[ -x "${PREFIX}/bin/hyprctl" ]]; then
      "${PREFIX}/bin/hyprctl" -i "${sig}" dispatch exit >/dev/null 2>&1 || true
    else
      kill -TERM "${HYPR_PID}" 2>/dev/null || true
    fi
    local waited=0
    while kill -0 "${HYPR_PID}" 2>/dev/null && [[ "${waited}" -lt 100 ]]; do
      sleep 0.1
      waited=$((waited + 1))
    done
    if kill -0 "${HYPR_PID}" 2>/dev/null; then
      if is_our_hyprland "${HYPR_PID}"; then
        err "Hyprland did not exit within 10s — sending KILL to identity-checked pid=${HYPR_PID}"
        kill -KILL "${HYPR_PID}" 2>/dev/null || true
      else
        err "post-exit identity loss on Hyprland pid=${HYPR_PID} — skipping KILL"
      fi
    fi
  fi
  wait "${HYPR_PID}" 2>/dev/null || true
  HYPR_PID=""
  rescue_and_sweep_hypr_runtime_dirs "${log_target}"
}

# finish <status> <x0_before> <x_sockets_before> <run_timeout> <log_target> —
# the single exit path: report the outcome, then enforce the two hygiene laws
# (our own socket gone, X0 untouched). Never returns.
finish() {
  local status="$1" x0_before="$2" x_sockets_before="$3" run_timeout="$4" log_target="$5"

  case "${status}" in
    124) log "SURVIVED: rootful Xwayland still running and still identity-checked after ${run_timeout}s (TERM sent) — see ${log_target}.xwayland.log" ;;
    125) log "IDENTITY-LOST: not reporting SURVIVED or DIED — see ${log_target}.xwayland.log" ;;
    *) log "DIED: Xwayland exit status ${status} — see ${log_target}.xwayland.log" ;;
  esac

  # Our own socket must be gone. Xwayland removes it on a clean shutdown;
  # this is the identity-checked backstop for when it does not.
  if [[ -n "${DISPLAY_NUM}" && -n "${XW_PID}" ]]; then
    remove_own_x_socket "${DISPLAY_NUM}" "${XW_PID}"
  fi
  [[ -n "${AUTH_FILE}" ]] && rm -f -- "${AUTH_FILE}"

  local x0_after
  x0_after="$(x0_fingerprint)"
  log "X0 after:  ${x0_after}"
  local socket_diff
  socket_diff="$(comm -3 <(printf '%s\n' "${x_sockets_before}") <(x_socket_listing) | tr '\t' ' ' | tr '\n' ';' | sed 's/;$//')"
  if [[ -n "${socket_diff}" ]]; then
    log "NOTE: ${X11_SOCKET_DIR} changed across this run: ${socket_diff}"
  else
    log "${X11_SOCKET_DIR} listing identical before/after"
  fi

  XW_PID=""
  CLIENT_PID=""
  HYPR_PID=""

  if [[ "${x0_before}" != "${x0_after}" ]]; then
    err "X0-HYGIENE-VIOLATION: /tmp/.X11-unix/X0 changed across this run"
    err "  before: ${x0_before}"
    err "  after:  ${x0_after}"
    exit 126
  fi
  log "X0 hygiene OK: inode+mtime identical before/after"

  trap - EXIT
  exit "${status}"
}

main "$@"
