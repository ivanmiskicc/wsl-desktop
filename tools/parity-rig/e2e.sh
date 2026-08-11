#!/usr/bin/env bash
# Deviation from global-constraints.md's `set -euo pipefail` default: this
# script's whole job is to run many independent checks against the rig and
# keep going past individual failures so the summary table at the end is
# complete — `-e` would abort the entire battery at the first FAIL. Same
# deviation, same reasoning, as build/rig/task8-autodetect-probe.sh. Every
# command whose failure is an expected possible outcome is checked
# explicitly below instead.
set -uo pipefail

# e2e.sh — one-command end-to-end pass over the WSLg parity rig: build
# check, rig lifecycle, patched Hyprland's WSLg-shaped behavior (process
# liveness, presentation liveness, true idle, damage locality, host
# protocol surface, XWayland argv, restart survival, dirty-state recovery,
# the production auto-detect path), and a clean teardown that leaves
# nothing running. See docs/verification.md for the measured numbers this
# run produces and what is NOT verifiable off real WSLg.
#
# Usage: e2e.sh
#
# Each check prints "[e2e] PASS/FAIL: <name> — <evidence>"; a summary table
# runs at the end; the exit code is 0 iff every check passed. Total runtime
# is a few minutes. Never touches the user's live wayland-1 session or its
# Hyprland instance — see hyprctl_i() below: every hyprctl call in this
# script requires an explicit, freshly-discovered instance signature, never
# hyprctl's own ambient-environment fallback (this machine's shell already
# has a real HYPRLAND_INSTANCE_SIGNATURE set, pointing at the live desktop
# — confirmed empirically while building this script: a bare `hyprctl
# version` with no `-i` silently answered from the LIVE compositor, not the
# rig's, because HYPRLAND_INSTANCE_SIGNATURE was inherited from the calling
# shell. Trap candidate for docs/traps.md, Task 16).

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." >/dev/null 2>&1 && pwd)"

RIG_DIR="${REPO_ROOT}/build/rig"
RIG_SCRIPT="${SCRIPT_DIR}/rig.sh"
RUN_HYPRLAND_SCRIPT="${SCRIPT_DIR}/run-hyprland.sh"
ASSERT_BASELINE_SCRIPT="${SCRIPT_DIR}/assert-baseline.sh"
SOCKET_NAME="wsl-parity-0"
RIG_WIDTH=1600
RIG_HEIGHT=900

log() { echo "[e2e] $*" >&2; }
err() { echo "[e2e] $*" >&2; }

# ---------------------------------------------------------------------------
# Result tracking — PASS/FAIL + one evidence line per check, aggregated into
# a summary table at the end. OVERALL_RC is the script's final exit code.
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
    # holds, but the property its NAME claims (e.g. literal host-size
    # tracking) is structurally unverifiable in this environment — a
    # disclosed, documented limitation, not a silent downgrade to PASS and
    # not a build-breaking FAIL either. Doesn't touch OVERALL_RC. See
    # docs/verification.md for why each XFAIL check is one.
    XFAIL) log "XFAIL: ${name} — ${evidence}" ;;
    *)
      err "FAIL: ${name} — ${evidence}"
      OVERALL_RC=1
      ;;
  esac
}

print_summary() {
  echo >&2
  echo "==================== e2e.sh summary ====================" >&2
  local i pass_n=0 fail_n=0 xfail_n=0
  for i in "${!RESULT_NAMES[@]}"; do
    printf '%-24s %-5s %s\n' "${RESULT_NAMES[$i]}" "${RESULT_STATUS[$i]}" "${RESULT_EVIDENCE[$i]}" >&2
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
# Emergency cleanup — guarantees no leftover Hyprland process or rig
# instance survives this script, even on an unexpected abort (Ctrl-C, an
# unhandled error). Normal-path cleanup clears these before exiting so this
# trap is a no-op on the happy path.
#
# Two pids are tracked, not one: CLEANUP_PID (`timeout`'s pid, from `$!`
# right after backgrounding) and CLEANUP_HYPR_PID (the actual Hyprland
# process, resolved once wait_for_signature finds it — see that function's
# comment for why `timeout`'s pid alone is not enough: killing only the
# wrapper orphans a still-running Hyprland instead of ending it, the exact
# bug fix round 1 found live in run_dirty_restart's original
# implementation, and which this trap had independently, silently). Kills
# both if both are set. CLEANUP_HYPR_PID gets an identity re-check right
# before the kill (is_our_hyprland, below) since it was discovered via a
# temporal pgrep diff, not a direct `$!` — cheap, and closes the TOCTOU gap
# between discovery and an emergency fire that could happen much later.
# ---------------------------------------------------------------------------

CLEANUP_PID=""
CLEANUP_HYPR_PID=""
CLEANUP_RIG_UP=0

emergency_cleanup() {
  local ec=$?
  if [[ -n "${CLEANUP_HYPR_PID}" ]] && is_our_hyprland "${CLEANUP_HYPR_PID}" && kill -0 "${CLEANUP_HYPR_PID}" 2>/dev/null; then
    err "emergency cleanup: killing leftover Hyprland pid=${CLEANUP_HYPR_PID}"
    kill -9 "${CLEANUP_HYPR_PID}" 2>/dev/null || true
  fi
  if [[ -n "${CLEANUP_PID}" ]] && kill -0 "${CLEANUP_PID}" 2>/dev/null; then
    err "emergency cleanup: killing leftover timeout wrapper pid=${CLEANUP_PID}"
    kill -9 "${CLEANUP_PID}" 2>/dev/null || true
  fi
  if [[ "${CLEANUP_RIG_UP}" -eq 1 ]]; then
    err "emergency cleanup: stopping rig"
    "${RIG_SCRIPT}" stop >/dev/null 2>&1 || true
  fi
  exit "${ec}"
}
trap emergency_cleanup EXIT

# is_our_hyprland <pid> — positive identity check, not just "appeared after
# launch". The before/after pgrep-diff technique used to resolve
# CUR_HYPR_PID (wait_for_signature, below) is temporal only: it proves a
# process named Hyprland appeared in the right window, not that it's the
# one THIS script launched. On this machine specifically that distinction
# matters — a live, real Hyprland desktop session is already running under
# the same comm name (global-constraints.md), and this script's only
# defense against ever mistaking the two for this task's own kill -9 test
# is this check. The reliable discriminator: this script only ever execs
# ${PREFIX}/bin/Hyprland (this build); the live desktop runs a different
# binary entirely (the system package, /usr/bin/Hyprland on this machine).
#
# A HYPRLAND_INSTANCE_SIGNATURE=<sig> match against /proc/<pid>/environ was
# also considered (fix round 1 review) but verified empirically NOT to
# work: Hyprland generates its runtime signature internally after exec and
# never re-exports it into its own process environment, so that key is
# absent from /proc/<pid>/environ for every correctly-launched instance
# regardless of which signature it ends up using (confirmed live: launched
# a real instance and grepped its own /proc/<pid>/environ — no
# HYPRLAND_INSTANCE_SIGNATURE key at all, not even a stale one, once this
# script's launch_bg unsets it before exec as documented below).
is_our_hyprland() {
  local pid="$1" exe
  [[ -n "${pid}" ]] || return 1
  exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"
  [[ -n "${exe}" && "${exe}" == "${PREFIX}/bin/Hyprland" ]]
}

# ---------------------------------------------------------------------------
# hyprctl_i — the ONLY way this script talks to a Hyprland instance.
# Requires an explicit signature (always freshly discovered via the
# runtime-dir diff in wait_for_signature below) and refuses to run with an
# empty one rather than letting hyprctl fall back to whatever
# HYPRLAND_INSTANCE_SIGNATURE happens to be set in this shell's environment.
# ---------------------------------------------------------------------------

hyprctl_i() {
  local sig="$1"
  shift
  if [[ -z "${sig}" ]]; then
    err "hyprctl_i called with an empty signature — refusing (would silently fall back to any ambient HYPRLAND_INSTANCE_SIGNATURE)"
    return 1
  fi
  "${PREFIX}/bin/hyprctl" -i "${sig}" "$@"
}

# ---------------------------------------------------------------------------
# Background-launch a scratch Hyprland instance on the rig, mirroring
# run-hyprland.sh's scratch-HOME/snapshot discipline but backgroundable so
# this script can interact with it (hyprctl, WAYLAND_DEBUG log growth)
# while it runs, then shut it down deliberately instead of waiting for a
# fixed timeout. Sets CUR_* globals consumed by the wait/check helpers
# below.
# ---------------------------------------------------------------------------

HYPR_RUNTIME_DIR="${XDG_RUNTIME_DIR:-}/hypr"
CUR_SCRATCH_HOME=""
CUR_LOG=""
CUR_PID=""
CUR_HYPR_PID=""
CUR_SIG=""
CUR_START_TS=0
CUR_HYPR_BEFORE=""
CUR_XW_BEFORE=""
CUR_HYPRPS_BEFORE=""

launch_bg() {
  local label="$1" timeout_s="$2"
  CUR_SCRATCH_HOME="${RIG_DIR}/e2e-home-${label}"
  local config_file="${CUR_SCRATCH_HOME}/.config/hypr/hyprland.conf"
  CUR_LOG="${RIG_DIR}/e2e-${label}.log"
  CUR_SIG=""

  rm -rf -- "${CUR_SCRATCH_HOME}"
  mkdir -p -- "$(dirname -- "${config_file}")"
  # Multi-line blocks only (hyprlang trap 3, docs/traps.md): a one-line
  # `block { key = val }` is silently ignored, no config error.
  # disable_hyprland_guiutils_check / disable_watchdog_warning suppress two
  # of the three startup notification banners Task 8 found animating a
  # damage band at startup; the third (outdated .conf format) has no config
  # gate and is accounted for explicitly in the damage-sample check below.
  cat >"${config_file}" <<'EOF'
debug {
    disable_logs = false
    enable_stdout_logs = true
}

misc {
    disable_hyprland_logo = true
    disable_hyprland_guiutils_check = true
    disable_watchdog_warning = true
}
EOF

  CUR_HYPR_BEFORE="$(find "${HYPR_RUNTIME_DIR}" -mindepth 1 -maxdepth 1 -print 2>/dev/null | sort)"
  CUR_XW_BEFORE="$(pgrep -x Xwayland 2>/dev/null | sort)"
  CUR_HYPRPS_BEFORE="$(pgrep -x Hyprland 2>/dev/null | sort)"
  CUR_HYPR_PID=""
  : >"${CUR_LOG}"

  # Same env shape as run-hyprland.sh's forced-shm path (see that script's
  # own comments for why AQ_DRM_DEVICES/LIBGL_ALWAYS_SOFTWARE/XKB_CONFIG_ROOT
  # are set this way). WAYLAND_DEBUG=1 is added here for the wire-level
  # attach/damage_buffer trace the liveness/idle/damage checks read.
  # unset HYPRLAND_INSTANCE_SIGNATURE is load-bearing, not defensive
  # decoration: this shell inherits a real one from the live desktop.
  # shellcheck disable=SC2030 # intentional: this backgrounded subshell's
  # env is scoped to the launched Hyprland process only, never read back in
  # the parent shell (unlike run-hyprland.sh's synchronous equivalent,
  # backgrounding here changes how shellcheck's data-flow analysis reports
  # this, not what the code actually does).
  (
    export HOME="${CUR_SCRATCH_HOME}"
    export XDG_CONFIG_HOME="${CUR_SCRATCH_HOME}/.config"
    export WAYLAND_DISPLAY="${SOCKET_NAME}"
    export AQ_NO_KMS_REQUIREMENT=1
    export AQ_DRM_DEVICES=/dev/dri/renderD128
    export AQ_FORCE_SHM=1
    export WAYLAND_DEBUG=1
    unset HYPRLAND_INSTANCE_SIGNATURE
    if [[ -z "${XKB_CONFIG_ROOT:-}" && -d /usr/share/X11/xkb ]]; then
      export XKB_CONFIG_ROOT=/usr/share/X11/xkb
    fi
    exec timeout --signal=TERM --kill-after=5 "${timeout_s}" \
      "${PREFIX}/bin/Hyprland" --config "${config_file}"
  ) >"${CUR_LOG}" 2>&1 &
  CUR_PID=$!
  CUR_START_TS=$(date +%s)
  CLEANUP_PID="${CUR_PID}"
  CLEANUP_HYPR_PID=""
}

# wait_for_signature — polls for the new $XDG_RUNTIME_DIR/hypr/<sig> dir
# this launch created (never trusts any pre-existing one), up to ~10s. Also
# resolves CUR_HYPR_PID — the actual Hyprland process, NOT CUR_PID (which
# is `timeout`'s pid: `timeout CMD` forks CMD as a child rather than
# exec-replacing itself with it, so `kill -9 "${CUR_PID}"` only kills the
# wrapper and silently orphans a still-running Hyprland — found live while
# building this script's own dirty-restart test, which is exactly why this
# resolution exists). The before/after pgrep diff that finds the candidate
# pid is temporal only, so it's gated on is_our_hyprland before being
# accepted — see that function's comment for why (this machine has a real,
# separate Hyprland instance already running). If the candidate fails
# identity, CUR_HYPR_PID is left empty rather than trusted; CUR_SIG is
# unaffected (resolved independently, via the runtime-dir path, which
# carries no such ambiguity). Returns 1 (leaving both empty) if the process
# died first or nothing appeared in time.
wait_for_signature() {
  local waited=0 new hp
  while [[ "${waited}" -lt 100 ]]; do
    new="$(comm -13 <(printf '%s\n' "${CUR_HYPR_BEFORE}") <(find "${HYPR_RUNTIME_DIR}" -mindepth 1 -maxdepth 1 -print 2>/dev/null | sort))"
    if [[ -n "${new}" ]]; then
      CUR_SIG="$(basename -- "$(head -1 <<<"${new}")")"
      hp="$(comm -13 <(printf '%s\n' "${CUR_HYPRPS_BEFORE}") <(pgrep -x Hyprland 2>/dev/null | sort))"
      hp="$(head -1 <<<"${hp}")"
      if is_our_hyprland "${hp}"; then
        CUR_HYPR_PID="${hp}"
        CLEANUP_HYPR_PID="${hp}"
      else
        err "wait_for_signature: candidate Hyprland pid=${hp:-<none>} failed identity check (exe != ${PREFIX}/bin/Hyprland) — leaving CUR_HYPR_PID unresolved"
      fi
      return 0
    fi
    if ! kill -0 "${CUR_PID}" 2>/dev/null; then
      return 1
    fi
    sleep 0.1
    waited=$((waited + 1))
  done
  return 1
}

# wait_until_elapsed <secs> — blocks until <secs> have passed since
# CUR_START_TS, or returns 1 immediately if the process dies first.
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

# rescue_and_sweep_current — same rescue-before-delete discipline as
# run-hyprland.sh: copy the runtime-dir log out (useful on a FAIL) before
# removing the directory this launch created, then the scratch HOME.
rescue_and_sweep_current() {
  local d f
  while IFS= read -r d; do
    [[ -n "${d}" ]] || continue
    if grep -qxF "${d}" <<<"${CUR_HYPR_BEFORE}"; then
      continue
    fi
    for f in "${d}/hyprland.log" "${d}/hyprlandd.log"; do
      [[ -s "${f}" ]] || continue
      cp -- "${f}" "${CUR_LOG}.hypr.log" 2>/dev/null || true
    done
    rm -rf -- "${d}"
  done < <(find "${HYPR_RUNTIME_DIR}" -mindepth 1 -maxdepth 1 -print 2>/dev/null)
  rm -rf -- "${CUR_SCRATCH_HOME}"
  CLEANUP_PID=""
  CLEANUP_HYPR_PID=""
}

# clean_shutdown_current — hyprctl dispatch exit, wait for the real exit
# status, confirm 0 and no core dump. Prints nothing; sets
# LAST_SHUTDOWN_STATUS / LAST_SHUTDOWN_EVIDENCE for the caller to record.
LAST_SHUTDOWN_STATUS="FAIL"
LAST_SHUTDOWN_EVIDENCE=""
clean_shutdown_current() {
  local dispatch_out status
  dispatch_out="$(hyprctl_i "${CUR_SIG}" dispatch exit 2>&1)"
  wait "${CUR_PID}"
  status=$?
  local core_lines
  core_lines=$(grep -c "dumped core" "${CUR_LOG}" 2>/dev/null || true)
  core_lines=${core_lines:-0}
  if [[ "${status}" -eq 0 && "${core_lines}" -eq 0 ]]; then
    LAST_SHUTDOWN_STATUS="PASS"
  else
    LAST_SHUTDOWN_STATUS="FAIL"
  fi
  LAST_SHUTDOWN_EVIDENCE="dispatch reply='${dispatch_out}' exit_status=${status} core_dump_lines=${core_lines}"
}

# count_attaches <log> — number of wl_surface.attach requests seen so far.
count_attaches() {
  grep -c -- ' -> wl_surface#[0-9]\+\.attach(' "$1" 2>/dev/null || true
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
    err "jq not found on PATH — needed to parse 'hyprctl -j monitors'"
    exit 1
  fi

  # shellcheck source=adapters/hyprland/scripts/env.sh
  source "${REPO_ROOT}/adapters/hyprland/scripts/env.sh"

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
  run_restart_survival
  run_dirty_restart
  run_autodetect_variant
  run_rig_stop

  print_summary
  trap - EXIT
  exit "${OVERALL_RC}"
}

check_build() {
  local hyprland_bin="${PREFIX}/bin/Hyprland" hyprctl_bin="${PREFIX}/bin/hyprctl"
  if [[ ! -x "${hyprland_bin}" ]]; then
    record FAIL "build-check" "${hyprland_bin} missing or not executable — build it first (adapters/hyprland/scripts/build-stack.sh)"
    return
  fi
  if [[ ! -x "${hyprctl_bin}" ]]; then
    record FAIL "build-check" "${hyprctl_bin} missing or not executable"
    return
  fi
  # hyprctl --help exits 1 by its own convention (no subcommand given) even
  # on success — not a useful exit-code smoke test. What actually indicates
  # a broken build/env is the dynamic linker failing to find a dependency
  # (e.g. "error while loading shared libraries: libhyprutils.so.13"),
  # which prints instead of the usage text and has nothing to do with the
  # exit code either. Check the output shape, not the exit code.
  local help_out
  help_out="$(unset HYPRLAND_INSTANCE_SIGNATURE; "${hyprctl_bin}" --help 2>&1)"
  if [[ "${help_out}" == *"error while loading shared libraries"* || "${help_out}" != *"flags:"* ]]; then
    record FAIL "build-check" "hyprctl --help did not print normal usage text (broken build or LD_LIBRARY_PATH?): ${help_out}"
    return
  fi
  local aq_n hy_n
  aq_n=$(find "${REPO_ROOT}/adapters/hyprland/patches/aquamarine" -maxdepth 1 -name '*.patch' 2>/dev/null | wc -l)
  hy_n=$(find "${REPO_ROOT}/adapters/hyprland/patches/hyprland" -maxdepth 1 -name '*.patch' 2>/dev/null | wc -l)
  record PASS "build-check" "Hyprland+hyprctl present and runnable; patches on disk: aquamarine=${aq_n} hyprland=${hy_n}"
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
  launch_bg "main" 40

  if ! wait_for_signature; then
    record FAIL "hyprland-launched" "no hypr runtime-dir signature appeared within 10s (or process died first) — see ${CUR_LOG}"
    rescue_and_sweep_current
    # Nothing downstream in this pass can run without a live instance.
    for name in alive-20s hyprctl-responds monitors-host-size xwayland-argv-shm \
      true-idle-window liveness-final-delta damage-sample clean-shutdown; do
      record FAIL "${name}" "skipped — hyprland-launched failed"
    done
    return
  fi
  record PASS "hyprland-launched" "signature=${CUR_SIG}"

  # XWayland argv: diff Xwayland pids before/after this specific launch so
  # this machine's own live-desktop Xwayland is never mistaken for the
  # rig's (bit Task 11; same technique repeated here). Xwayland forks some
  # seconds after the hypr runtime-dir signature appears (X server init is
  # slower than Hyprland's own IPC bootstrap), so this polls instead of
  # checking once.
  local xw_after new_xw waited=0
  while [[ "${waited}" -lt 80 ]]; do
    xw_after="$(pgrep -x Xwayland 2>/dev/null | sort)"
    new_xw="$(comm -13 <(printf '%s\n' "${CUR_XW_BEFORE}") <(printf '%s\n' "${xw_after}"))"
    [[ -n "${new_xw}" ]] && break
    sleep 0.1
    waited=$((waited + 1))
  done
  if [[ -z "${new_xw}" ]]; then
    record FAIL "xwayland-argv-shm" "no new Xwayland process observed within 8s of launch"
  else
    local xw_pid cmdline found=0
    for xw_pid in ${new_xw}; do
      cmdline="$(tr '\0' ' ' <"/proc/${xw_pid}/cmdline" 2>/dev/null || true)"
      if [[ "${cmdline}" == *" -shm"* || "${cmdline}" == *" -shm "* ]]; then
        found=1
        record PASS "xwayland-argv-shm" "pid=${xw_pid} argv: ${cmdline}"
        break
      fi
    done
    [[ "${found}" -eq 1 ]] || record FAIL "xwayland-argv-shm" "new Xwayland pid(s) ${new_xw} — none had -shm in argv"
  fi

  if ! wait_until_elapsed 20; then
    record FAIL "alive-20s" "process died before reaching 20s — see ${CUR_LOG}"
    rescue_and_sweep_current
    for name in hyprctl-responds monitors-host-size true-idle-window \
      liveness-final-delta damage-sample clean-shutdown; do
      record FAIL "${name}" "skipped — alive-20s failed"
    done
    return
  fi
  record PASS "alive-20s" "still running $(($(date +%s) - CUR_START_TS))s after launch"

  local version_out
  if version_out="$(hyprctl_i "${CUR_SIG}" version 2>&1)" && grep -q "v0.56.2" <<<"${version_out}"; then
    record PASS "hyprctl-responds" "$(head -1 <<<"${version_out}")"
  else
    record FAIL "hyprctl-responds" "hyprctl version failed or did not report the pinned v0.56.2 tag: ${version_out}"
  fi

  local mon_json full_w full_h
  full_w=1280
  full_h=720
  if mon_json="$(hyprctl_i "${CUR_SIG}" -j monitors 2>&1)" \
    && full_w="$(jq -r '.[0].width' <<<"${mon_json}" 2>/dev/null)" \
    && full_h="$(jq -r '.[0].height' <<<"${mon_json}" 2>/dev/null)" \
    && [[ "${full_w}" =~ ^[0-9]+$ && "${full_h}" =~ ^[0-9]+$ && "${full_w}" -gt 0 && "${full_h}" -gt 0 ]]; then
    record XFAIL "monitors-host-size" "hyprctl monitors reports ${full_w}x${full_h}; rig requested ${RIG_WIDTH}x${RIG_HEIGHT} — differ BY DESIGN: weston's headless desktop-shell configures every toplevel at 0x0/empty-states regardless of backend --width/--height (confirmed Task 9, reconfirmed this run), so aquamarine falls back to its hardcoded modes[0] seed; literal host-size tracking is structurally unverifiable under headless weston, hence XFAIL not PASS — see docs/verification.md for the attempted real-RDP-peer test and why it's an environment limitation, not a regression"
  else
    full_w=1280
    full_h=720
    record FAIL "monitors-host-size" "hyprctl -j monitors did not return a parseable width/height: ${mon_json:-<no output>}"
  fi

  # True-idle window: after the ~20s startup-notification settle margin,
  # measure new attaches over a quiet 5s span. Asserts exactly 0 — every
  # measured run this session (report + docs/verification.md) held at
  # precisely 0, so a looser "<5 is still fine" band would claim more
  # slack than the evidence ever needed (fix round 1). If a legitimate,
  # understood nonzero floor ever shows up on a future run, loosen this
  # back deliberately, with a doc update explaining why — not silently.
  local idle_i0 idle_i1 idle_delta
  idle_i0=$(count_attaches "${CUR_LOG}")
  sleep 5
  idle_i1=$(count_attaches "${CUR_LOG}")
  idle_delta=$((idle_i1 - idle_i0))
  if [[ "${idle_delta}" -eq 0 ]]; then
    record PASS "true-idle-window" "0 new wl_surface.attach over a 5s quiet window (attach count held at ${idle_i0})"
  else
    record FAIL "true-idle-window" "${idle_delta} new attach(es) over a quiet 5s window (expected exactly 0) — compositor is still producing frames with nothing changing (every frame is an RDP re-encode on real WSLg)"
  fi

  # Liveness + damage sample: a deliberate stimulus (movecursor twice, like
  # Tasks 8/9's own methodology) right at the end of the run, bracketed by
  # a log line-number marker. Proves presentation liveness with a
  # controlled trigger rather than hoping ambient activity exists in the
  # final seconds (stronger than a passive T-5s/T-0 sample: it doesn't
  # depend on incidental animation still running near shutdown).
  local trigger_line l0 l1
  trigger_line=$(wc -l <"${CUR_LOG}")
  l0="${idle_i1}"
  hyprctl_i "${CUR_SIG}" dispatch movecursor 200 200 >/dev/null 2>&1
  sleep 0.3
  hyprctl_i "${CUR_SIG}" dispatch movecursor 260 240 >/dev/null 2>&1
  sleep 1.5
  l1=$(count_attaches "${CUR_LOG}")
  if [[ "${l1}" -gt "${l0}" ]]; then
    record PASS "liveness-final-delta" "attach count ${l0} -> ${l1} in response to a deliberate trigger, seconds before shutdown — not stalled"
  else
    record FAIL "liveness-final-delta" "attach count unchanged (${l0}) after dispatching movecursor twice — presentation may be stalled (SURVIVED-but-stalled is exactly what this check exists to catch)"
  fi

  local rects full_area min_area max_area count
  rects="$(tail -n +"${trigger_line}" "${CUR_LOG}" \
    | grep -oE 'damage_buffer\([0-9]+, [0-9]+, [0-9]+, [0-9]+\)' \
    | sed -E 's/damage_buffer\(([0-9]+), ([0-9]+), ([0-9]+), ([0-9]+)\)/\1 \2 \3 \4/')"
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
  histogram="$(tail -n +"${trigger_line}" "${CUR_LOG}" \
    | grep -oE 'damage_buffer\([0-9]+, [0-9]+, [0-9]+, [0-9]+\)' \
    | sort | uniq -c | sort -rn | tr '\n' ';' | sed 's/;$//')"
  if [[ "${count}" -gt 0 && "${min_area}" -ge 0 ]]; then
    local min_pct
    min_pct="$(awk -v a="${min_area}" -v f="${full_area}" 'BEGIN{printf "%.2f", (a/f)*100}')"
    # 10% is a generous bound: the actual cursor-sized rects measured
    # during development were ~0.4% of frame (64x64 of 1280x720); a
    # pre-existing, documented notification-overlay artifact (see
    # docs/verification.md) can co-occur in the same triggered frame, so
    # this asserts on the SMALLEST rect present (proof damage tracking is
    # granular) rather than requiring every rect in the window to be small.
    if awk -v a="${min_area}" -v f="${full_area}" 'BEGIN{exit !(a/f < 0.10)}' && [[ "${max_area}" -lt "${full_area}" ]]; then
      record PASS "damage-sample" "smallest rect ${min_pct}% of frame (${min_area}px of ${full_area}px), not full-frame every commit; rects: ${histogram}"
    else
      record FAIL "damage-sample" "smallest rect was ${min_pct}% of frame or damage never sub-full-frame; rects: ${histogram}"
    fi
  else
    record FAIL "damage-sample" "no damage_buffer lines observed after the trigger"
  fi

  clean_shutdown_current
  record "${LAST_SHUTDOWN_STATUS}" "clean-shutdown" "${LAST_SHUTDOWN_EVIDENCE}"
  rescue_and_sweep_current
}

run_restart_survival() {
  local i cycle_report="" all_ok=1 sig_ok exit_status
  for i in 1 2 3; do
    launch_bg "restart${i}" 15
    if ! wait_for_signature; then
      cycle_report+="cycle${i}: FAILED to launch; "
      all_ok=0
      rescue_and_sweep_current
      continue
    fi
    sig_ok=1
    wait_until_elapsed 4 || sig_ok=0
    if [[ "${sig_ok}" -eq 1 ]] && ! hyprctl_i "${CUR_SIG}" version >/dev/null 2>&1; then
      sig_ok=0
    fi
    clean_shutdown_current
    exit_status="${LAST_SHUTDOWN_STATUS}"
    if [[ "${sig_ok}" -eq 1 && "${exit_status}" == "PASS" ]]; then
      cycle_report+="cycle${i}: ok; "
    else
      cycle_report+="cycle${i}: FAILED (${LAST_SHUTDOWN_EVIDENCE}); "
      all_ok=0
    fi
    rescue_and_sweep_current
  done
  if [[ "${all_ok}" -eq 1 ]]; then
    record PASS "restart-survival-3x" "3/3 start+clean-exit cycles in one rig session: ${cycle_report}"
  else
    record FAIL "restart-survival-3x" "${cycle_report}"
  fi
}

run_dirty_restart() {
  launch_bg "dirty" 30
  if ! wait_for_signature; then
    record FAIL "dirty-restart-kill9" "first instance never launched — see ${CUR_LOG}"
    rescue_and_sweep_current
    return
  fi
  wait_until_elapsed 4 || true
  local killed_ok=1
  hyprctl_i "${CUR_SIG}" version >/dev/null 2>&1 || killed_ok=0
  # CUR_HYPR_PID is already identity-gated at discovery (wait_for_signature
  # only accepts a candidate that passes is_our_hyprland); re-checking here
  # too is a deliberate second look right at the dangerous action, not
  # redundancy — closes the gap between discovery and this kill actually
  # firing. Refuses (fails the check) rather than kills on any doubt.
  if [[ -z "${CUR_HYPR_PID}" ]] || ! is_our_hyprland "${CUR_HYPR_PID}"; then
    killed_ok=0
    err "dirty-restart-kill9: refusing to kill — pid=${CUR_HYPR_PID:-<unresolved>} did not pass is_our_hyprland"
  else
    # Kill the actual Hyprland process, not CUR_PID (that's `timeout`'s pid
    # — see wait_for_signature's comment on why killing it would only
    # orphan Hyprland instead of ending it).
    kill -9 "${CUR_HYPR_PID}" 2>/dev/null || true
    local waited=0
    while kill -0 "${CUR_HYPR_PID}" 2>/dev/null && [[ "${waited}" -lt 30 ]]; do
      sleep 0.1
      waited=$((waited + 1))
    done
    if kill -0 "${CUR_HYPR_PID}" 2>/dev/null; then
      killed_ok=0
    fi
  fi
  wait "${CUR_PID}" 2>/dev/null || true
  rescue_and_sweep_current

  local baseline_out baseline_rc
  baseline_out="$("${ASSERT_BASELINE_SCRIPT}" 2>&1)"
  baseline_rc=$?

  launch_bg "dirty-restart" 15
  local relaunch_ok=1
  if ! wait_for_signature; then
    relaunch_ok=0
  else
    wait_until_elapsed 3 || relaunch_ok=0
    if [[ "${relaunch_ok}" -eq 1 ]] && ! hyprctl_i "${CUR_SIG}" version >/dev/null 2>&1; then
      relaunch_ok=0
    fi
  fi
  local restart_shutdown="PASS"
  if [[ "${relaunch_ok}" -eq 1 ]]; then
    clean_shutdown_current
    restart_shutdown="${LAST_SHUTDOWN_STATUS}"
  fi
  rescue_and_sweep_current

  if [[ "${killed_ok}" -eq 1 && "${baseline_rc}" -eq 0 && "${relaunch_ok}" -eq 1 && "${restart_shutdown}" == "PASS" ]]; then
    record PASS "dirty-restart-kill9" "kill -9 mid-run confirmed dead, rig socket still passed assert-baseline, fresh instance launched+responded+exited cleanly on the same rig session"
  else
    record FAIL "dirty-restart-kill9" "killed_ok=${killed_ok} baseline_rc=${baseline_rc} relaunch_ok=${relaunch_ok} restart_shutdown=${restart_shutdown} (baseline: ${baseline_out})"
  fi
}

run_autodetect_variant() {
  local log="${RIG_DIR}/e2e-autodetect.log" rc
  "${RUN_HYPRLAND_SCRIPT}" --log "${log}" --timeout 12 --drm-devices /dev/dri/renderD128 --no-force-shm >/dev/null 2>&1
  rc=$?
  local reason_line
  reason_line="$(grep -m1 'presenting through wl_shm' "${log}" 2>/dev/null || true)"
  if [[ "${rc}" -eq 124 && "${reason_line}" == *"host advertises no usable"* ]]; then
    record PASS "auto-detect-variant" "SURVIVED (exit 124), auto-engaged shm without AQ_FORCE_SHM: ${reason_line}"
  else
    record FAIL "auto-detect-variant" "exit=${rc}; reason line: ${reason_line:-<none found>} — see ${log}"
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
