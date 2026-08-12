#!/usr/bin/env bash
# Deviation from global-constraints.md's `set -euo pipefail` default: same
# reason as e2e.sh — this script's whole job is to run many independent
# checks and keep going past individual failures so the summary table at the
# end is complete. Every command whose failure is an expected possible
# outcome is checked explicitly.
set -uo pipefail

# e2e-sway.sh — one-command end-to-end pass over the WSLg parity rig for the
# wlroots family: build check, rig lifecycle, unpatched sway's WSLg-shaped
# behavior (process liveness, presentation liveness, true idle, damage
# locality, IPC surface, the launcher's generated mode line, restart
# survival, dirty-state recovery) and a clean teardown that leaves nothing
# running.
#
# Usage: e2e-sway.sh
#
# Each check prints "[e2e-sway] PASS/FAIL/XFAIL: <name> — <evidence>"; a
# summary table runs at the end; the exit code is 0 iff every check passed
# or xfailed. Never touches the user's live wayland-1 session.
#
# WHY THIS IS A SEPARATE SCRIPT rather than `e2e.sh --compositor sway`:
# almost nothing in e2e.sh's machinery survives the change of compositor.
# Its instance discovery is a $XDG_RUNTIME_DIR/hypr/<signature> directory
# diff plus a pgrep race (sway needs none of it — this script backgrounds a
# subshell that execs sway directly, so $! IS sway's pid, the run-sway.sh
# discipline); its IPC is hyprctl -i <signature> (sway's is a socket path
# derived from that pid); its config writer emits hyprlang blocks; and it
# has whole checks with no sway analogue (XWayland argv, the AQ_FORCE_SHM
# auto-detect variant) while sway needs checks Hyprland does not (the
# generated mode line's refresh-rate trap, below). A --compositor flag
# would have meant a branch in nearly every function of a file whose green
# run is a hard, standing regression requirement for the Hyprland adapter.
# The cost of this decision, stated plainly rather than left for a reviewer
# to find: record()/print_summary and the PASS/FAIL/XFAIL vocabulary are
# duplicated from e2e.sh, near-verbatim. That duplication was chosen over
# extracting a shared library, because extracting one would have meant
# editing e2e.sh — the exact file this decision exists to leave untouched.
#
# The stimulus for the liveness and damage checks is a mapped client
# (weston-terminal), not a cursor move. e2e.sh dispatches `movecursor` at
# Hyprland; the equivalent does nothing here, because the headless rig
# advertises no wl_seat, so sway's seat0 comes up with zero capabilities and
# no cursor to move (`swaymsg seat - cursor move` returns success and
# damages nothing — measured). A client that maps, moves, and unmaps is the
# stimulus that actually produces frames on this backend.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"

RIG_DIR="${REPO_ROOT}/build/rig"
RIG_SCRIPT="${SCRIPT_DIR}/rig.sh"
ASSERT_BASELINE_SCRIPT="${SCRIPT_DIR}/assert-baseline.sh"
SOCKET_NAME="wsl-parity-0"
RIG_WIDTH=1600
RIG_HEIGHT=900

# The client used as a presentation stimulus. Identity-checked before any
# signal is ever sent to it, exactly like sway itself.
CLIENT_BIN="/usr/bin/weston-terminal"
CLIENT_TITLE="Wayland Terminal"

log() { echo "[e2e-sway] $*" >&2; }
err() { echo "[e2e-sway] $*" >&2; }

# ---------------------------------------------------------------------------
# Result tracking — same vocabulary as e2e.sh (see the header for why it is
# duplicated rather than shared).
# ---------------------------------------------------------------------------

RESULT_NAMES=()
RESULT_STATUS=()
RESULT_EVIDENCE=()
OVERALL_RC=0

record() {
  local status="$1" name="$2" evidence="$3"
  RESULT_NAMES+=("${name}")
  RESULT_STATUS+=("${status}")
  RESULT_EVIDENCE+=("${evidence}")
  case "${status}" in
    PASS) log "PASS: ${name} — ${evidence}" ;;
    # XFAIL: the check ran and the property it's actually able to verify
    # holds, but the property its NAME claims is structurally unverifiable
    # in this environment — a disclosed limitation, not a silent downgrade
    # to PASS and not a build-breaking FAIL either. Doesn't touch
    # OVERALL_RC.
    XFAIL) log "XFAIL: ${name} — ${evidence}" ;;
    *)
      err "FAIL: ${name} — ${evidence}"
      OVERALL_RC=1
      ;;
  esac
}

print_summary() {
  echo >&2
  echo "================== e2e-sway.sh summary ==================" >&2
  local i pass_n=0 fail_n=0 xfail_n=0
  for i in "${!RESULT_NAMES[@]}"; do
    printf '%-28s %-5s %s\n' "${RESULT_NAMES[$i]}" "${RESULT_STATUS[$i]}" "${RESULT_EVIDENCE[$i]}" >&2
    case "${RESULT_STATUS[$i]}" in
      PASS) pass_n=$((pass_n + 1)) ;;
      XFAIL) xfail_n=$((xfail_n + 1)) ;;
      *) fail_n=$((fail_n + 1)) ;;
    esac
  done
  echo "==========================================================" >&2
  if [[ "${OVERALL_RC}" -eq 0 ]]; then
    log "ALL CHECKS PASSED (${pass_n} passed, ${xfail_n} known-limitation xfail)"
  else
    err "SOME CHECKS FAILED (${pass_n} passed, ${fail_n} failed, ${xfail_n} xfail)"
  fi
}

# ---------------------------------------------------------------------------
# Identity checks. Nothing in this script is ever killed by name, and no pid
# is signalled without re-reading /proc/<pid>/exe right at the dangerous
# action — the pid could have been recycled since it was discovered.
# ---------------------------------------------------------------------------

is_our_sway() {
  local pid="$1" exe
  [[ -n "${pid}" ]] || return 1
  exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"
  [[ -n "${exe}" && "${exe}" == "${PREFIX}/bin/sway" ]]
}

is_our_client() {
  local pid="$1" exe
  [[ -n "${pid}" ]] || return 1
  exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"
  [[ -n "${exe}" && "${exe}" == "$(readlink -f "${CLIENT_BIN}" 2>/dev/null)" ]]
}

# ---------------------------------------------------------------------------
# Emergency cleanup — no leftover sway or stimulus client survives this
# script, even on an unexpected abort. No-op on the happy path.
# ---------------------------------------------------------------------------

CLEANUP_SWAY_PID=""
CLEANUP_CLIENT_PID=""
CLEANUP_RIG_UP=0

emergency_cleanup() {
  local ec=$?
  if [[ -n "${CLEANUP_CLIENT_PID}" ]] && is_our_client "${CLEANUP_CLIENT_PID}" && kill -0 "${CLEANUP_CLIENT_PID}" 2>/dev/null; then
    err "emergency cleanup: killing leftover stimulus client pid=${CLEANUP_CLIENT_PID}"
    kill -9 "${CLEANUP_CLIENT_PID}" 2>/dev/null || true
  fi
  if [[ -n "${CLEANUP_SWAY_PID}" ]] && is_our_sway "${CLEANUP_SWAY_PID}" && kill -0 "${CLEANUP_SWAY_PID}" 2>/dev/null; then
    err "emergency cleanup: killing leftover sway pid=${CLEANUP_SWAY_PID}"
    kill -9 "${CLEANUP_SWAY_PID}" 2>/dev/null || true
  fi
  if [[ "${CLEANUP_RIG_UP}" -eq 1 ]]; then
    err "emergency cleanup: stopping rig"
    "${RIG_SCRIPT}" stop >/dev/null 2>&1 || true
  fi
  exit "${ec}"
}
trap emergency_cleanup EXIT

# ---------------------------------------------------------------------------
# swaymsg_s — the ONLY way this script talks to a sway instance. Requires an
# explicit socket path and refuses an empty one rather than letting swaymsg
# fall back to an ambient SWAYSOCK (this shell may have one from anywhere;
# same discipline as e2e.sh's hyprctl_i refusing an empty signature).
# ---------------------------------------------------------------------------

swaymsg_s() {
  local sock="$1"
  shift
  if [[ -z "${sock}" ]]; then
    err "swaymsg_s called with an empty socket path — refusing (would silently fall back to any ambient SWAYSOCK)"
    return 1
  fi
  "${PREFIX}/bin/swaymsg" -s "${sock}" "$@"
}

# ---------------------------------------------------------------------------
# Launching sway on the rig
# ---------------------------------------------------------------------------

CUR_SCRATCH_HOME=""
CUR_LOG=""
CUR_PID=""
CUR_SOCK=""
CUR_START_TS=0
CUR_CLIENT_PID=""

# write_scratch_config <file> [extra directives...] — the rig's own config,
# NOT the shipped one. `swaybg_command -` is rig-only: sway's spawn_swaybg()
# runs on every config load regardless of any `output bg` directive
# (Task 3's discovery), and an untracked child process is exactly what this
# script's pid-anchored discipline cannot manage. The shipped config pack
# deliberately does not carry that line — stock sway's wallpaper is the
# user's, not ours.
write_scratch_config() {
  local config_file="$1"
  shift
  mkdir -p -- "$(dirname -- "${config_file}")"
  {
    echo "xwayland disable"
    echo "swaybg_command -"
    local line
    for line in "$@"; do
      echo "${line}"
    done
  } >"${config_file}"
}

# launch_bg <label> [extra config directives...] — backgrounds a subshell
# that execs sway directly, so CUR_PID is sway's own pid with no wrapper in
# between (docs/traps.md #12: `timeout CMD &` gives you the wrapper's pid
# and orphans CMD when you signal it). Returns 1 if sway never reached exec.
launch_bg() {
  local label="$1"
  shift
  CUR_SCRATCH_HOME="${RIG_DIR}/e2e-sway-home-${label}"
  CUR_LOG="${RIG_DIR}/e2e-sway-${label}.log"
  CUR_SOCK=""
  CUR_CLIENT_PID=""
  rm -rf -- "${CUR_SCRATCH_HOME}"
  local config_file="${CUR_SCRATCH_HOME}/.config/sway/config"
  write_scratch_config "${config_file}" "$@"
  : >"${CUR_LOG}"

  # WLR_BACKENDS/WLR_RENDERER are the wlroots-adapter env
  # (global-constraints.md); no AQ_*/HYPRLAND_* var belongs on this path.
  # WAYLAND_DEBUG=1 gives the wire-level attach/damage_buffer trace the
  # liveness, idle and damage checks read. SWAYSOCK is unset so no ambient
  # value leaks into sway's own environment.
  #
  # XKB_CONFIG_ROOT: libxkbcommon is built into build/prefix and looks for
  # keymap data under $PREFIX/share/X11/xkb, which has none — point it at
  # the system copy (read-only, no sudo), same as run-sway.sh.
  # shellcheck disable=SC2030 # intentional: this backgrounded subshell's env
  # is scoped to the launched sway process only and is never read back in the
  # parent shell (same note e2e.sh's launch_bg carries for the same reason).
  (
    export HOME="${CUR_SCRATCH_HOME}"
    export XDG_CONFIG_HOME="${CUR_SCRATCH_HOME}/.config"
    export WAYLAND_DISPLAY="${SOCKET_NAME}"
    export WLR_BACKENDS=wayland
    export WLR_RENDERER=pixman
    export WAYLAND_DEBUG=1
    unset SWAYSOCK
    if [[ -z "${XKB_CONFIG_ROOT:-}" && -d /usr/share/X11/xkb ]]; then
      export XKB_CONFIG_ROOT=/usr/share/X11/xkb
    fi
    exec "${PREFIX}/bin/sway" --config "${config_file}"
  ) >"${CUR_LOG}" 2>&1 &
  CUR_PID=$!
  CUR_START_TS=$(date +%s)
  CLEANUP_SWAY_PID="${CUR_PID}"

  # The backgrounded subshell is bash for a moment before it execs sway —
  # poll /proc/<pid>/exe rather than trusting $! is already sway.
  local waited=0
  while ! is_our_sway "${CUR_PID}"; do
    if ! kill -0 "${CUR_PID}" 2>/dev/null; then
      return 1
    fi
    sleep 0.1
    waited=$((waited + 1))
    [[ "${waited}" -ge 100 ]] && return 1
  done

  # sway's IPC socket path is deterministic and keyed off its OWN pid
  # ($XDG_RUNTIME_DIR/sway-ipc.<uid>.<pid>.sock, ipc_user_sockaddr() in
  # sway/ipc-server.c). SWAYSOCK only ever lands in sway's own environment,
  # never back here, so it is derived rather than read.
  CUR_SOCK="${XDG_RUNTIME_DIR}/sway-ipc.$(id -u).${CUR_PID}.sock"
  waited=0
  while [[ ! -S "${CUR_SOCK}" ]] && [[ "${waited}" -lt 100 ]]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  [[ -S "${CUR_SOCK}" ]]
}

wait_until_elapsed() {
  local target="$1"
  while [[ $(($(date +%s) - CUR_START_TS)) -lt "${target}" ]]; do
    if ! kill -0 "${CUR_PID}" 2>/dev/null; then
      return 1
    fi
    sleep 0.2
  done
  return 0
}

# count_attaches <log> — wl_surface.attach requests sway has sent to the
# rig's compositor. Only sway's own stream is ever in this log: every client
# this script spawns is started with WAYLAND_DEBUG removed from its
# environment (spawn_client below), because a child would otherwise inherit
# both the variable and sway's stderr and silently inflate this count —
# which is exactly what made Task 3's wire log carry two interleaved streams.
count_attaches() {
  grep -c -- ' -> wl_surface#[0-9]\+\.attach(' "$1" 2>/dev/null || true
}

# spawn_client — map a real client, and resolve its pid from sway's own view
# tree rather than by name. Sets CUR_CLIENT_PID (identity-checked) or
# leaves it empty.
spawn_client() {
  swaymsg_s "${CUR_SOCK}" "exec env -u WAYLAND_DEBUG ${CLIENT_BIN} 2>/dev/null" >/dev/null 2>&1
  local waited=0 pid=""
  while [[ "${waited}" -lt 60 ]]; do
    pid="$(swaymsg_s "${CUR_SOCK}" -t get_tree 2>/dev/null \
      | jq -r --arg t "${CLIENT_TITLE}" '.. | objects | select(.name? == $t) | .pid' 2>/dev/null | head -1)"
    if [[ -n "${pid}" && "${pid}" != "null" ]]; then
      break
    fi
    sleep 0.1
    waited=$((waited + 1))
  done
  if [[ -z "${pid}" || "${pid}" == "null" ]]; then
    CUR_CLIENT_PID=""
    return 1
  fi
  if ! is_our_client "${pid}"; then
    err "spawn_client: pid=${pid} from get_tree does not identity-check as ${CLIENT_BIN} — not tracking it"
    CUR_CLIENT_PID=""
    return 1
  fi
  CUR_CLIENT_PID="${pid}"
  CLEANUP_CLIENT_PID="${pid}"
  return 0
}

# close_client — ask sway to close it (the polite path), then confirm. Any
# forced kill is identity-checked immediately before firing.
close_client() {
  [[ -n "${CUR_CLIENT_PID}" ]] || return 0
  swaymsg_s "${CUR_SOCK}" "[pid=${CUR_CLIENT_PID}] kill" >/dev/null 2>&1
  local waited=0
  while kill -0 "${CUR_CLIENT_PID}" 2>/dev/null && [[ "${waited}" -lt 30 ]]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  if kill -0 "${CUR_CLIENT_PID}" 2>/dev/null && is_our_client "${CUR_CLIENT_PID}"; then
    kill -9 "${CUR_CLIENT_PID}" 2>/dev/null || true
  fi
  CUR_CLIENT_PID=""
  CLEANUP_CLIENT_PID=""
}

# clean_shutdown_current — `swaymsg exit`, then sway's real exit status.
# swaymsg's OWN exit code is deliberately ignored: sway closes the IPC
# socket as it tears down, so swaymsg reports "Unable to receive IPC
# response" and exits 1 on a perfectly clean shutdown (measured). The
# status that matters is sway's.
LAST_SHUTDOWN_STATUS="FAIL"
LAST_SHUTDOWN_EVIDENCE=""
clean_shutdown_current() {
  local status core_lines
  swaymsg_s "${CUR_SOCK}" exit >/dev/null 2>&1 || true
  local waited=0
  while kill -0 "${CUR_PID}" 2>/dev/null && [[ "${waited}" -lt 100 ]]; do
    sleep 0.1
    waited=$((waited + 1))
  done
  if kill -0 "${CUR_PID}" 2>/dev/null; then
    LAST_SHUTDOWN_STATUS="FAIL"
    LAST_SHUTDOWN_EVIDENCE="sway still running 10s after 'swaymsg exit'"
    return
  fi
  if wait "${CUR_PID}" 2>/dev/null; then
    status=0
  else
    status=$?
  fi
  core_lines=$(grep -c "dumped core" "${CUR_LOG}" 2>/dev/null || true)
  core_lines=${core_lines:-0}
  if [[ "${status}" -eq 0 && "${core_lines}" -eq 0 ]]; then
    LAST_SHUTDOWN_STATUS="PASS"
  else
    LAST_SHUTDOWN_STATUS="FAIL"
  fi
  LAST_SHUTDOWN_EVIDENCE="exit_status=${status} core_dump_lines=${core_lines}"
  CLEANUP_SWAY_PID=""
}

sweep_current() {
  rm -rf -- "${CUR_SCRATCH_HOME}"
  CLEANUP_SWAY_PID=""
  CLEANUP_CLIENT_PID=""
}

# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------

main() {
  if [[ -z "${XDG_RUNTIME_DIR:-}" ]]; then
    err "XDG_RUNTIME_DIR is not set"
    exit 1
  fi
  if ! command -v jq >/dev/null 2>&1; then
    err "jq not found on PATH — needed to parse 'swaymsg -t get_tree'"
    exit 1
  fi

  # shellcheck source=adapters/hyprland/scripts/env.sh
  source "${REPO_ROOT}/adapters/hyprland/scripts/env.sh"

  # Before anything of ours runs, so the sweep at the end can tell a swaybg
  # this run leaked from one that was already there.
  SWAYBG_BEFORE="$(swaybg_pids)"

  check_build
  if [[ "${RESULT_STATUS[-1]}" == "FAIL" ]]; then
    print_summary
    trap - EXIT
    exit "${OVERALL_RC}"
  fi

  check_rig_start
  if [[ "${RESULT_STATUS[-1]}" == "FAIL" ]]; then
    print_summary
    trap - EXIT
    exit "${OVERALL_RC}"
  fi
  CLEANUP_RIG_UP=1

  check_assert_baseline
  if [[ "${RESULT_STATUS[-1]}" == "FAIL" ]]; then
    "${RIG_SCRIPT}" stop >/dev/null 2>&1 || true
    CLEANUP_RIG_UP=0
    print_summary
    trap - EXIT
    exit "${OVERALL_RC}"
  fi

  run_main_pass
  run_generated_mode_line
  run_restart_survival
  run_dirty_restart
  run_leftover_sweep
  run_rig_stop

  print_summary
  trap - EXIT
  exit "${OVERALL_RC}"
}

check_build() {
  local sway_bin="${PREFIX}/bin/sway" swaymsg_bin="${PREFIX}/bin/swaymsg"
  if [[ ! -x "${sway_bin}" ]]; then
    record FAIL "build-check" "${sway_bin} missing or not executable — build it first (adapters/wlroots/scripts/build-sway.sh)"
    return
  fi
  if [[ ! -x "${swaymsg_bin}" ]]; then
    record FAIL "build-check" "${swaymsg_bin} missing or not executable"
    return
  fi
  local ver
  ver="$("${sway_bin}" --version 2>&1)"
  if [[ "${ver}" == *"error while loading shared libraries"* || "${ver}" != *"sway version 1.12"* ]]; then
    record FAIL "build-check" "sway --version did not report the pinned 1.12 (broken build or LD_LIBRARY_PATH?): ${ver}"
    return
  fi
  # The wlroots family ships ZERO patches by design (v1 is a pure
  # integration adapter) — the opposite of e2e.sh's patch-count evidence,
  # and asserted here so a patch quietly appearing on this path is caught.
  local patch_n
  patch_n=$(find "${REPO_ROOT}/adapters/wlroots/patches" -maxdepth 2 -name '*.patch' 2>/dev/null | wc -l)
  if [[ "${patch_n}" -ne 0 ]]; then
    record FAIL "build-check" "${ver}; but ${patch_n} patch(es) on disk under adapters/wlroots/patches — v1 is unpatched by design (global-constraints.md), a patch here is a BLOCKED-report, not a quiet change"
    return
  fi
  record PASS "build-check" "${ver}; swaymsg present; patches on disk: wlroots=0 (unpatched by design)"
}

check_rig_start() {
  local out rc
  out="$("${RIG_SCRIPT}" start --width "${RIG_WIDTH}" --height "${RIG_HEIGHT}" 2>&1)"
  rc=$?
  if [[ "${rc}" -ne 0 ]]; then
    record FAIL "rig-start" "rig.sh start exited ${rc}: ${out}"
    return
  fi
  out="$("${RIG_SCRIPT}" status 2>&1)"
  rc=$?
  if [[ "${rc}" -ne 0 ]]; then
    record FAIL "rig-start" "rig.sh status exited ${rc} right after start: ${out}"
    return
  fi
  record PASS "rig-start" "headless, ${RIG_WIDTH}x${RIG_HEIGHT}: ${out}"
}

check_assert_baseline() {
  local out rc
  out="$("${ASSERT_BASELINE_SCRIPT}" 2>&1)"
  rc=$?
  if [[ "${rc}" -ne 0 ]]; then
    record FAIL "assert-baseline" "assert-baseline.sh exited ${rc}: ${out}"
    return
  fi
  record PASS "assert-baseline" "no dmabuf global, wl_shm/wl_compositor/xdg_wm_base announced (matches WSLg)"
}

run_main_pass() {
  if ! launch_bg "main"; then
    record FAIL "sway-launched" "sway never reached exec, or its IPC socket never appeared — see ${CUR_LOG}"
    for name in alive-20s swaymsg-responds outputs-host-size true-idle-window \
      liveness-client-map damage-sample clean-shutdown; do
      record FAIL "${name}" "skipped — sway-launched failed"
    done
    sweep_current
    return
  fi
  record PASS "sway-launched" "pid=${CUR_PID} (identity-checked as ${PREFIX}/bin/sway), ipc socket ${CUR_SOCK}"

  if ! wait_until_elapsed 20; then
    record FAIL "alive-20s" "process died before reaching 20s — see ${CUR_LOG}"
    for name in swaymsg-responds outputs-host-size true-idle-window \
      liveness-client-map damage-sample clean-shutdown; do
      record FAIL "${name}" "skipped — alive-20s failed"
    done
    sweep_current
    return
  fi
  record PASS "alive-20s" "still running $(($(date +%s) - CUR_START_TS))s after launch"

  local version_out
  if version_out="$(swaymsg_s "${CUR_SOCK}" -t get_version 2>&1)" \
    && grep -q '"human_readable": "1.12' <<<"${version_out}"; then
    record PASS "swaymsg-responds" "$(jq -r '.human_readable' <<<"${version_out}" 2>/dev/null)"
  else
    record FAIL "swaymsg-responds" "swaymsg -t get_version failed or did not report the pinned 1.12: ${version_out}"
  fi

  local out_json out_name out_w out_h
  out_w=1280
  out_h=720
  if out_json="$(swaymsg_s "${CUR_SOCK}" -t get_outputs 2>&1)" \
    && out_name="$(jq -r '.[0].name' <<<"${out_json}" 2>/dev/null)" \
    && out_w="$(jq -r '.[0].rect.width' <<<"${out_json}" 2>/dev/null)" \
    && out_h="$(jq -r '.[0].rect.height' <<<"${out_json}" 2>/dev/null)" \
    && [[ "${out_w}" =~ ^[0-9]+$ && "${out_h}" =~ ^[0-9]+$ && "${out_w}" -gt 0 && "${out_h}" -gt 0 ]]; then
    if [[ "${out_name}" == "WL-1" ]]; then
      record XFAIL "outputs-host-size" "output ${out_name} is ${out_w}x${out_h}; rig requested ${RIG_WIDTH}x${RIG_HEIGHT} — differ BY DESIGN and for a different reason than e2e.sh's XFAIL of the same name: with no mode directive, wlroots' wayland backend seeds its nested output at a hardcoded 1280x720 (backend/wayland/output.c's wlr_output_state_set_custom_mode(&state, 1280, 720, 0)) and weston's headless desktop-shell configures every toplevel at 0x0, so nothing ever tells it the rig's size. Not unverifiable in general though: WITH a mode directive the size is honored exactly — see the generated-mode-line check below, which sets 1600x900 and gets 1600x900 back"
    else
      record FAIL "outputs-host-size" "expected the wlroots wayland-backend output name WL-1 (backend/wayland/output.c numbers outputs \"WL-%zu\"), got '${out_name}' — the window title pattern the launchers use ('wlroots - WL*') is derived from this name"
    fi
  else
    out_w=1280
    out_h=720
    record FAIL "outputs-host-size" "swaymsg -t get_outputs did not return a parseable rect: ${out_json:-<no output>}"
  fi

  # True idle: no clients, nothing changing. Asserts exactly 0, the same
  # floor e2e.sh holds Hyprland to — every measured sway run this session
  # held at precisely 0 too, with and without a client mapped. On real
  # WSLg every frame is an RDP re-encode, so a nonzero floor is a bandwidth
  # cost, not a curiosity. (Task 3's ~38 attaches/second was not an idle
  # floor: its rig run had `weston-terminal --shell=/usr/bin/yes` scrolling
  # in it the whole time.)
  local idle_i0 idle_i1 idle_delta
  idle_i0=$(count_attaches "${CUR_LOG}")
  sleep 5
  idle_i1=$(count_attaches "${CUR_LOG}")
  idle_delta=$((idle_i1 - idle_i0))
  if [[ "${idle_delta}" -eq 0 ]]; then
    record PASS "true-idle-window" "0 new wl_surface.attach over a 5s quiet window (attach count held at ${idle_i0})"
  else
    record FAIL "true-idle-window" "${idle_delta} new attach(es) over a quiet 5s window (expected exactly 0) — sway is producing frames with nothing changing"
  fi

  # Presentation liveness, with a deliberate stimulus near the end of the
  # run: SURVIVED alone masks a stalled compositor, and on this backend a
  # stall is not hypothetical — a mode line with a refresh rate produces a
  # sway that answers IPC forever and presents nothing (see
  # run_generated_mode_line).
  local l0 l1
  l0="${idle_i1}"
  if [[ ! -x "${CLIENT_BIN}" ]]; then
    record XFAIL "liveness-client-map" "${CLIENT_BIN} not installed — no stimulus available in this environment (a mapped client is the only thing that produces frames on a headless rig with no wl_seat); idle floor above still measured"
    record XFAIL "damage-sample" "skipped — no stimulus client available"
  elif ! spawn_client; then
    record FAIL "liveness-client-map" "client never appeared in sway's tree within 6s (or failed its identity check) — see ${CUR_LOG}"
    record FAIL "damage-sample" "skipped — stimulus client never mapped"
  else
    sleep 1
    l1=$(count_attaches "${CUR_LOG}")
    if [[ "${l1}" -gt "${l0}" ]]; then
      record PASS "liveness-client-map" "attach count ${l0} -> ${l1} when a client mapped (pid=${CUR_CLIENT_PID}, identity-checked), seconds before shutdown — not stalled"
    else
      record FAIL "liveness-client-map" "attach count unchanged (${l0}) after a client mapped — presentation is stalled (alive-but-blank is exactly what this check exists to catch)"
    fi

    # Damage locality: float the client, shrink it, move it. A tiled
    # full-screen window only ever damages ~the whole output; a small
    # floating one moving is what shows whether damage is tracked per
    # region at all.
    swaymsg_s "${CUR_SOCK}" "[pid=${CUR_CLIENT_PID}] floating enable" >/dev/null 2>&1
    swaymsg_s "${CUR_SOCK}" "[pid=${CUR_CLIENT_PID}] resize set width 320 height 200" >/dev/null 2>&1
    sleep 1.5
    local damage_line
    damage_line=$(wc -l <"${CUR_LOG}")
    swaymsg_s "${CUR_SOCK}" "[pid=${CUR_CLIENT_PID}] move position 400 300" >/dev/null 2>&1
    sleep 1.5
    check_damage_sample "${damage_line}" "${out_w}" "${out_h}"
    close_client
  fi

  clean_shutdown_current
  record "${LAST_SHUTDOWN_STATUS}" "clean-shutdown" "swaymsg exit -> ${LAST_SHUTDOWN_EVIDENCE}"
  sweep_current
}

# check_damage_sample <log-line-marker> <output-width> <output-height>
check_damage_sample() {
  local marker="$1" full_w="$2" full_h="$3"
  local rects full_area min_area max_area count
  rects="$(tail -n +"${marker}" "${CUR_LOG}" \
    | grep -oE ' -> wl_surface#[0-9]+\.damage_buffer\([0-9]+, [0-9]+, [0-9]+, [0-9]+\)' \
    | grep -oE '\([0-9]+, [0-9]+, [0-9]+, [0-9]+\)' \
    | sed -E 's/\(([0-9]+), ([0-9]+), ([0-9]+), ([0-9]+)\)/\1 \2 \3 \4/')"
  full_area=$((full_w * full_h))
  min_area=-1
  max_area=-1
  count=0
  if [[ -n "${rects}" ]]; then
    local rw rh area
    while read -r _ _ rw rh; do
      [[ -n "${rw}" && -n "${rh}" ]] || continue
      area=$((rw * rh))
      count=$((count + 1))
      if [[ "${min_area}" -lt 0 || "${area}" -lt "${min_area}" ]]; then
        min_area="${area}"
      fi
      if [[ "${area}" -gt "${max_area}" ]]; then
        max_area="${area}"
      fi
    done <<<"${rects}"
  fi
  local histogram
  histogram="$(tail -n +"${marker}" "${CUR_LOG}" \
    | grep -oE 'damage_buffer\([0-9]+, [0-9]+, [0-9]+, [0-9]+\)' \
    | sort | uniq -c | sort -rn | head -6 | tr '\n' ';' | sed 's/;$//')"
  if [[ "${count}" -le 0 || "${min_area}" -lt 0 ]]; then
    record FAIL "damage-sample" "no damage_buffer lines observed after moving the floating client"
    return
  fi
  local min_pct
  min_pct="$(awk -v a="${min_area}" -v f="${full_area}" 'BEGIN{printf "%.2f", (a/f)*100}')"
  # Same 10% bound e2e.sh uses for Hyprland: generous next to the rects
  # actually measured here (a 2x452 sliver, 0.10% of frame), and it asserts
  # on the SMALLEST rect — proof damage is tracked per region — rather than
  # requiring every rect in the window to be small.
  if awk -v a="${min_area}" -v f="${full_area}" 'BEGIN{exit !(a/f < 0.10)}' && [[ "${max_area}" -lt "${full_area}" ]]; then
    record PASS "damage-sample" "${count} rects; smallest ${min_pct}% of frame (${min_area}px of ${full_area}px), largest ${max_area}px < full frame; rects: ${histogram}"
  else
    record FAIL "damage-sample" "${count} rects; smallest was ${min_pct}% of frame or damage was full-frame; rects: ${histogram}"
  fi
}

# ---------------------------------------------------------------------------
# The generated mode line — the check that exists because of what Task 5
# found. The launcher writes `output * mode WxH` into wsl-generated.conf;
# this runs sway on exactly that shape and proves it still presents, then
# runs the shape the launcher used to write (WxH@RHz) and proves why it
# doesn't.
# ---------------------------------------------------------------------------

run_generated_mode_line() {
  local mode_w=1600 mode_h=900

  if ! launch_bg "modeline" "output * mode ${mode_w}x${mode_h}"; then
    record FAIL "generated-mode-line" "sway never came up with a generated-shape mode line — see ${CUR_LOG}"
    record FAIL "mode-line-refresh-trap" "skipped — generated-mode-line failed"
    sweep_current
    return
  fi
  sleep 3
  local size_ok="no" got_w got_h attaches
  got_w="$(swaymsg_s "${CUR_SOCK}" -t get_outputs 2>/dev/null | jq -r '.[0].rect.width' 2>/dev/null)"
  got_h="$(swaymsg_s "${CUR_SOCK}" -t get_outputs 2>/dev/null | jq -r '.[0].rect.height' 2>/dev/null)"
  [[ "${got_w}" == "${mode_w}" && "${got_h}" == "${mode_h}" ]] && size_ok="yes"
  attaches=$(count_attaches "${CUR_LOG}")
  if [[ "${attaches}" -gt 0 && "${size_ok}" == "yes" ]]; then
    record PASS "generated-mode-line" "config carried 'output * mode ${mode_w}x${mode_h}' (the shape integration/launcher/sway writes): output came up exactly ${got_w}x${got_h} AND presented ${attaches} buffer(s) — the host-derived mode takes effect without costing presentation"
  else
    record FAIL "generated-mode-line" "config carried 'output * mode ${mode_w}x${mode_h}': output is ${got_w}x${got_h} (wanted ${mode_w}x${mode_h}), ${attaches} attach(es) — see ${CUR_LOG}"
  fi
  clean_shutdown_current
  sweep_current

  # Negative control. Same config, refresh rate added — the exact line the
  # launcher wrote before Task 5. wlroots' wayland backend rejects any
  # custom mode with a nonzero refresh (backend/wayland/output.c's
  # output_test: "Refresh rates are not supported"), sway's fallback search
  # then gives up and DISABLES the only output ("Unable to find valid
  # config with output WL-1, disabling", sway/config/output.c:956) while
  # still reporting "Commit of 1 outputs succeeded". The result answers
  # IPC, lists workspaces, accepts clients — and never presents a frame.
  if ! launch_bg "modeline-hz" "output * mode ${mode_w}x${mode_h}@60Hz"; then
    record FAIL "mode-line-refresh-trap" "sway did not come up at all with a refresh-carrying mode line — see ${CUR_LOG}"
    sweep_current
    return
  fi
  sleep 6
  local hz_attaches ipc_alive="no"
  hz_attaches=$(count_attaches "${CUR_LOG}")
  swaymsg_s "${CUR_SOCK}" -t get_version >/dev/null 2>&1 && ipc_alive="yes"
  if [[ "${hz_attaches}" -eq 0 && "${ipc_alive}" == "yes" ]]; then
    record PASS "mode-line-refresh-trap" "control holds: 'output * mode ${mode_w}x${mode_h}@60Hz' presents 0 buffers while IPC still answers (alive-but-blank). This is why the launcher writes no refresh rate, and why 'sway --validate' cannot be the only gate — it parses and exits before any backend commit, so it passes this config"
  elif [[ "${hz_attaches}" -gt 0 ]]; then
    record XFAIL "mode-line-refresh-trap" "control FLIPPED: a refresh-carrying mode line presented ${hz_attaches} buffer(s), so this wlroots no longer rejects nonzero refresh on the wayland backend. Nothing is broken — the launcher's rate-less line is still correct — but the reason it omits the rate has changed and should be re-checked against backend/wayland/output.c"
  else
    record FAIL "mode-line-refresh-trap" "neither expected outcome: attaches=${hz_attaches} ipc_alive=${ipc_alive} — see ${CUR_LOG}"
  fi
  clean_shutdown_current
  sweep_current
}

run_restart_survival() {
  local i cycle_report="" all_ok=1 ipc_ok
  for i in 1 2 3; do
    if ! launch_bg "restart${i}"; then
      cycle_report+="cycle${i}: FAILED to launch; "
      all_ok=0
      sweep_current
      continue
    fi
    ipc_ok=1
    wait_until_elapsed 4 || ipc_ok=0
    if [[ "${ipc_ok}" -eq 1 ]] && ! swaymsg_s "${CUR_SOCK}" -t get_version >/dev/null 2>&1; then
      ipc_ok=0
    fi
    clean_shutdown_current
    if [[ "${ipc_ok}" -eq 1 && "${LAST_SHUTDOWN_STATUS}" == "PASS" ]]; then
      cycle_report+="cycle${i}: ok; "
    else
      cycle_report+="cycle${i}: FAILED (ipc_ok=${ipc_ok} ${LAST_SHUTDOWN_EVIDENCE}); "
      all_ok=0
    fi
    sweep_current
  done
  if [[ "${all_ok}" -eq 1 ]]; then
    record PASS "restart-survival-3x" "3/3 start+clean-exit cycles in one rig session: ${cycle_report}"
  else
    record FAIL "restart-survival-3x" "${cycle_report}"
  fi
}

run_dirty_restart() {
  if ! launch_bg "dirty"; then
    record FAIL "dirty-restart-kill9" "first instance never launched — see ${CUR_LOG}"
    sweep_current
    return
  fi
  wait_until_elapsed 4 || true
  local killed_ok=1
  swaymsg_s "${CUR_SOCK}" -t get_version >/dev/null 2>&1 || killed_ok=0
  # CUR_PID came from $! on a subshell that execs sway, and was already
  # identity-gated in launch_bg. Re-checking here is a deliberate second
  # look right at the dangerous action, not redundancy — it closes the gap
  # between launch and this kill actually firing. Refuses rather than kills
  # on any doubt.
  if ! is_our_sway "${CUR_PID}"; then
    killed_ok=0
    err "dirty-restart-kill9: refusing to kill — pid=${CUR_PID:-<unresolved>} did not pass is_our_sway"
  else
    kill -9 "${CUR_PID}" 2>/dev/null || true
    local waited=0
    while kill -0 "${CUR_PID}" 2>/dev/null && [[ "${waited}" -lt 30 ]]; do
      sleep 0.1
      waited=$((waited + 1))
    done
    if kill -0 "${CUR_PID}" 2>/dev/null; then
      killed_ok=0
    fi
  fi
  wait "${CUR_PID}" 2>/dev/null || true
  local stale_sock="${CUR_SOCK}"
  sweep_current

  local baseline_out baseline_rc
  baseline_out="$("${ASSERT_BASELINE_SCRIPT}" 2>&1)"
  baseline_rc=$?

  local relaunch_ok=1
  if ! launch_bg "dirty-restart"; then
    relaunch_ok=0
  else
    wait_until_elapsed 3 || relaunch_ok=0
    if [[ "${relaunch_ok}" -eq 1 ]] && ! swaymsg_s "${CUR_SOCK}" -t get_version >/dev/null 2>&1; then
      relaunch_ok=0
    fi
  fi
  local restart_shutdown="PASS"
  if [[ "${relaunch_ok}" -eq 1 ]]; then
    clean_shutdown_current
    restart_shutdown="${LAST_SHUTDOWN_STATUS}"
  fi
  sweep_current

  # A kill -9'd sway cannot unlink its own IPC socket. Left behind, it is
  # only litter (the next instance's path is keyed off ITS pid, so nothing
  # collides), but it is litter worth naming rather than discovering later.
  local stale_note="none"
  [[ -S "${stale_sock}" ]] && stale_note="${stale_sock} (orphaned by kill -9, harmless: next instance's socket path is keyed off its own pid)"

  if [[ "${killed_ok}" -eq 1 && "${baseline_rc}" -eq 0 && "${relaunch_ok}" -eq 1 && "${restart_shutdown}" == "PASS" ]]; then
    record PASS "dirty-restart-kill9" "identity-checked kill -9 mid-run confirmed dead, rig socket still passed assert-baseline, fresh instance launched+answered IPC+exited cleanly on the same rig session; stale ipc socket: ${stale_note}"
  else
    record FAIL "dirty-restart-kill9" "killed_ok=${killed_ok} baseline_rc=${baseline_rc} relaunch_ok=${relaunch_ok} restart_shutdown=${restart_shutdown} (baseline: ${baseline_out})"
  fi
}

# swaybg_pids — every live swaybg, resolved through /proc/<pid>/exe rather
# than trusted from a name. Snapshotted before the passes and compared after
# (the same before/after diff e2e.sh uses for Xwayland) because sway spawns
# the SYSTEM swaybg, which is also what a developer's own live desktop is
# very likely running: identity alone cannot tell those two apart, but "did
# not exist before this script started" can.
swaybg_pids() {
  local d pid exe out=""
  for d in /proc/[0-9]*; do
    pid="${d##*/}"
    exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"
    [[ "${exe##*/}" == "swaybg" ]] && out+="${pid} "
  done
  printf '%s' "${out}"
}

SWAYBG_BEFORE=""

# run_leftover_sweep — walks /proc; never greps a process list by name for
# anything it would act on. Scoped to what THIS script is responsible for:
# sway instances out of this repo's prefix, the stimulus client, and any
# swaybg that appeared while it ran. Deliberately does NOT flag every
# build/prefix process (a Hyprland from the same prefix belongs to e2e.sh or
# to another session — this script never launches one, so calling one of
# those a leftover of this run would be a lie).
run_leftover_sweep() {
  local d pid exe leftovers="" new_bg=""
  for d in /proc/[0-9]*; do
    pid="${d##*/}"
    exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"
    [[ -n "${exe}" ]] || continue
    if [[ "${exe}" == "${PREFIX}/bin/sway" ]]; then
      leftovers+="${pid}:${exe} "
    elif is_our_client "${pid}"; then
      leftovers+="${pid}:${exe} "
    fi
  done
  local bg
  for bg in $(swaybg_pids); do
    grep -qw "${bg}" <<<"${SWAYBG_BEFORE}" || new_bg+="${bg} "
  done
  if [[ -z "${leftovers}" && -z "${new_bg}" ]]; then
    record PASS "no-leftover-processes" "no ${PREFIX}/bin/sway and no ${CLIENT_BIN} still running (identity-resolved via /proc/<pid>/exe, never by name); no swaybg appeared during this run — the rig config's 'swaybg_command -' held (Task 3 found spawn_swaybg runs on every config load regardless of any bg directive)"
  else
    record FAIL "no-leftover-processes" "still running: ${leftovers:-none}; swaybg processes that appeared during this run: ${new_bg:-none}"
  fi
}

run_rig_stop() {
  local out rc
  out="$("${RIG_SCRIPT}" stop 2>&1)"
  rc=$?
  CLEANUP_RIG_UP=0
  if [[ "${rc}" -ne 0 ]]; then
    record FAIL "rig-stop-clean" "rig.sh stop exited ${rc}: ${out}"
    return
  fi
  local status_out status_rc
  status_out="$("${RIG_SCRIPT}" status 2>&1)"
  status_rc=$?
  if [[ "${status_rc}" -eq 0 ]]; then
    record FAIL "rig-stop-clean" "rig.sh status still reports running after stop: ${status_out}"
    return
  fi
  if [[ -S "${XDG_RUNTIME_DIR}/${SOCKET_NAME}" ]]; then
    record FAIL "rig-stop-clean" "socket ${XDG_RUNTIME_DIR}/${SOCKET_NAME} still present after stop"
    return
  fi
  record PASS "rig-stop-clean" "no pid, no socket, status reports not running"
}

main
