#!/usr/bin/env bash
# Deviation from global-constraints.md's `set -euo pipefail` default: like
# tools/parity-rig/e2e.sh, this script runs many independent assertions and
# keeps going past individual failures so the summary at the end is
# complete — `-e` would abort the whole battery at the first FAIL.
set -uo pipefail

# launcher-dryrun.sh — exercises integration/launcher/hyprland's dry-run
# contract (WSLDESK_DRY_RUN=1: one `EXPORT name=value` line per env var it
# would set, one `ACTION <desc>` line per side effect, nothing
# side-effectful actually happens, exit 0) under three mocked environments,
# per Task 13 Step 3 of
# docs/superpowers/plans/2026-08-10-hyprland-wslg-v0.1.md:
#   1. no WAYLAND_DISPLAY                    -> must refuse
#   2. WAYLAND_DISPLAY set, no dxg mock       -> llvmpipe path
#   3. WAYLAND_DISPLAY set, WSLDESK_TEST_DXG=1 -> d3d12 path
#
# Every invocation below runs the launcher under `env -i` with a minimal,
# fixed PATH and a fresh scratch HOME (never the real one) — this is what
# makes the mocked environments actually isolated rather than merely
# assumed to be, and it is also itself part of what this script verifies:
# a real dry run must never touch anything outside that scratch HOME.
#
# The decision logic under test (GPU auto-detect, the cursor-marker probe)
# is the launcher's REAL code, not reimplemented here — WSLDESK_TEST_DXG=1
# and WSLDESK_TEST_LIBAQUAMARINE=<path> are test-only hooks the launcher
# itself defines for exactly this purpose (see its header comment).

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." >/dev/null 2>&1 && pwd)"
LAUNCHER="${REPO_ROOT}/integration/launcher/hyprland"

log() { echo "[launcher-dryrun] $*" >&2; }
err() { echo "[launcher-dryrun] $*" >&2; }

# ---------------------------------------------------------------------------
# Result tracking (same shape as e2e.sh): PASS/FAIL/SKIP + one evidence
# line per check, aggregated into a summary table. OVERALL_RC is the exit
# code; SKIP never touches it (used only for the one check that depends on
# a build artifact this checkout may not have built yet).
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
    SKIP) log "SKIP: ${name} — ${evidence}" ;;
    *)
      err "FAIL: ${name} — ${evidence}"
      OVERALL_RC=1
      ;;
  esac
}

print_summary() {
  echo >&2
  echo "==================== launcher-dryrun.sh summary ====================" >&2
  local i pass_n=0 fail_n=0 skip_n=0
  for i in "${!RESULT_NAMES[@]}"; do
    printf '%-52s %-5s %s\n' "${RESULT_NAMES[$i]}" "${RESULT_STATUS[$i]}" "${RESULT_EVIDENCE[$i]}" >&2
    case "${RESULT_STATUS[$i]}" in
      PASS) pass_n=$((pass_n + 1)) ;;
      SKIP) skip_n=$((skip_n + 1)) ;;
      *) fail_n=$((fail_n + 1)) ;;
    esac
  done
  echo "======================================================================" >&2
  if [[ "${OVERALL_RC}" -eq 0 ]]; then
    log "ALL CHECKS PASSED (${pass_n} passed, ${skip_n} skipped)"
  else
    err "SOME CHECKS FAILED (${pass_n} passed, ${fail_n} failed, ${skip_n} skipped)"
  fi
}

# ---------------------------------------------------------------------------
# Isolated launcher invocation
# ---------------------------------------------------------------------------

SCRATCH_BASE="$(mktemp -d)"
# shellcheck disable=SC2317  # only called via the trap below; false
# positive on this script's size (same class as env.sh's disable).
cleanup() { rm -rf -- "${SCRATCH_BASE}"; }
trap cleanup EXIT

LAST_STDOUT=""
LAST_STDERR=""
LAST_EXIT=0
LAST_HOME=""

# run_launcher <label> [VAR=VAL ...] — runs the launcher under `env -i`
# (nothing ambient leaks in: not this shell's WAYLAND_DISPLAY, not its
# HYPRLAND_INSTANCE_SIGNATURE, nothing) with only a minimal PATH, a fresh
# scratch $HOME unique to <label>, and WSLDESK_DRY_RUN=1 plus whatever
# VAR=VAL pairs the caller adds. Captures stdout/stderr/exit into LAST_*.
run_launcher() {
  local label="$1"
  shift
  LAST_HOME="${SCRATCH_BASE}/${label}"
  mkdir -p -- "${LAST_HOME}"
  local out_file="${SCRATCH_BASE}/${label}.stdout"
  local err_file="${SCRATCH_BASE}/${label}.stderr"

  env -i \
    PATH="/usr/bin:/bin" \
    HOME="${LAST_HOME}" \
    USER="${USER:-tester}" \
    WSLDESK_DRY_RUN=1 \
    "$@" \
    "${LAUNCHER}" >"${out_file}" 2>"${err_file}"
  LAST_EXIT=$?

  LAST_STDOUT="$(cat -- "${out_file}")"
  LAST_STDERR="$(cat -- "${err_file}")"
}

# assert_no_generated_config <label> — the dry-run contract's central
# promise: this file must never exist afterward, whichever env exported
# what.
assert_no_generated_config() {
  local label="$1"
  local conf="${SCRATCH_BASE}/${label}/.config/hypr/wsl-generated.conf"
  if [[ ! -e "${conf}" ]]; then
    record PASS "${label}: dry run wrote no config file" "checked ${conf}"
  else
    record FAIL "${label}: dry run wrote no config file" "found ${conf}"
  fi
}

# ---------------------------------------------------------------------------
# Safety net: this script must never touch the REAL user's config,
# regardless of the env -i isolation above actually working. Snapshot it
# before any test runs, diff after.
# ---------------------------------------------------------------------------

REAL_GENERATED_CONF="${HOME}/.config/hypr/wsl-generated.conf"
REAL_CONF_BEFORE=""
if [[ -e "${REAL_GENERATED_CONF}" ]]; then
  REAL_CONF_BEFORE="$(cat -- "${REAL_GENERATED_CONF}")"
fi

# ---------------------------------------------------------------------------
# Mocked environment 1: no WAYLAND_DISPLAY -> must refuse
# ---------------------------------------------------------------------------

test_env1_no_wayland_display() {
  run_launcher "env1-no-wayland-display"

  if [[ "${LAST_EXIT}" -ne 0 ]]; then
    record PASS "env1: refuses without WAYLAND_DISPLAY" "exit=${LAST_EXIT}"
  else
    record FAIL "env1: refuses without WAYLAND_DISPLAY" "expected nonzero exit, got 0"
  fi

  if grep -q "WAYLAND_DISPLAY is not set" <<<"${LAST_STDERR}"; then
    record PASS "env1: clear error message" "stderr mentions WAYLAND_DISPLAY"
  else
    record FAIL "env1: clear error message" "stderr was: ${LAST_STDERR}"
  fi

  if [[ -z "${LAST_STDOUT}" ]]; then
    record PASS "env1: no EXPORT/ACTION lines on refusal" "stdout empty"
  else
    record FAIL "env1: no EXPORT/ACTION lines on refusal" "stdout was: ${LAST_STDOUT}"
  fi
}

# ---------------------------------------------------------------------------
# Mocked environment 2: WAYLAND_DISPLAY set, no dxg mock -> llvmpipe path
# ---------------------------------------------------------------------------

test_env2_llvmpipe_path() {
  run_launcher "env2-llvmpipe" WAYLAND_DISPLAY=wayland-0

  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "env2: exits 0" "exit=${LAST_EXIT}"
  else
    record FAIL "env2: exits 0" "exit=${LAST_EXIT} stderr=${LAST_STDERR}"
  fi

  local expected=(
    "EXPORT AQ_NO_KMS_REQUIREMENT=1"
    "EXPORT AQ_DRM_DEVICES=/dev/dri/card0"
    "EXPORT HYPRLAND_FORCE_SOFTWARE=1"
  )
  local e
  for e in "${expected[@]}"; do
    if grep -qxF "${e}" <<<"${LAST_STDOUT}"; then
      record PASS "env2: ${e}" "present"
    else
      record FAIL "env2: ${e}" "missing from stdout: ${LAST_STDOUT}"
    fi
  done

  if grep -qE '^EXPORT AQ_WAYLAND_MODE=[0-9]+x[0-9]+@[0-9]+$' <<<"${LAST_STDOUT}"; then
    record PASS "env2: EXPORT AQ_WAYLAND_MODE=WxH@Hz" "present, well-formed"
  else
    record FAIL "env2: EXPORT AQ_WAYLAND_MODE=WxH@Hz" "missing/malformed in: ${LAST_STDOUT}"
  fi

  local export_count
  export_count="$(grep -c '^EXPORT ' <<<"${LAST_STDOUT}" || true)"
  if [[ "${export_count}" -eq 4 ]]; then
    record PASS "env2: exactly 4 EXPORT lines" "count=${export_count}"
  else
    record FAIL "env2: exactly 4 EXPORT lines" "count=${export_count}, stdout=${LAST_STDOUT}"
  fi

  local d3d12_vars=(LD_LIBRARY_PATH MESA_LOADER_DRIVER_OVERRIDE GALLIUM_DRIVER HYPRLAND_EGL_PREFER_GBM HYPRLAND_IMPLICIT_FINISH)
  local leaked="" v
  for v in "${d3d12_vars[@]}"; do
    grep -q "^EXPORT ${v}=" <<<"${LAST_STDOUT}" && leaked="${leaked}${v} "
  done
  if [[ -z "${leaked}" ]]; then
    record PASS "env2: no d3d12 exports leak into the llvmpipe path" "none of: ${d3d12_vars[*]}"
  else
    record FAIL "env2: no d3d12 exports leak into the llvmpipe path" "found: ${leaked}"
  fi

  if grep -qF "ACTION query the Windows primary display's real mode" <<<"${LAST_STDOUT}"; then
    record PASS "env2: mode query is announced, not executed" "ACTION line present"
  else
    record FAIL "env2: mode query is announced, not executed" "stdout=${LAST_STDOUT}"
  fi

  assert_no_generated_config "env2-llvmpipe"
}

# ---------------------------------------------------------------------------
# Mocked environment 3: WAYLAND_DISPLAY set + WSLDESK_TEST_DXG=1 -> d3d12
# ---------------------------------------------------------------------------

test_env3_d3d12_path() {
  run_launcher "env3-d3d12" WAYLAND_DISPLAY=wayland-0 WSLDESK_TEST_DXG=1

  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "env3: exits 0" "exit=${LAST_EXIT}"
  else
    record FAIL "env3: exits 0" "exit=${LAST_EXIT} stderr=${LAST_STDERR}"
  fi

  local expected=(
    "EXPORT AQ_NO_KMS_REQUIREMENT=1"
    "EXPORT AQ_DRM_DEVICES=/dev/dri/card0"
    "EXPORT LD_LIBRARY_PATH=/usr/lib/wsl/lib"
    "EXPORT MESA_LOADER_DRIVER_OVERRIDE=d3d12"
    "EXPORT GALLIUM_DRIVER=d3d12"
    "EXPORT HYPRLAND_EGL_PREFER_GBM=1"
    "EXPORT HYPRLAND_IMPLICIT_FINISH=1"
  )
  local e
  for e in "${expected[@]}"; do
    if grep -qxF "${e}" <<<"${LAST_STDOUT}"; then
      record PASS "env3: ${e}" "present"
    else
      record FAIL "env3: ${e}" "missing from stdout: ${LAST_STDOUT}"
    fi
  done

  if grep -qE '^EXPORT AQ_WAYLAND_MODE=[0-9]+x[0-9]+@[0-9]+$' <<<"${LAST_STDOUT}"; then
    record PASS "env3: EXPORT AQ_WAYLAND_MODE=WxH@Hz" "present, well-formed"
  else
    record FAIL "env3: EXPORT AQ_WAYLAND_MODE=WxH@Hz" "missing/malformed in: ${LAST_STDOUT}"
  fi

  if grep -q "^EXPORT HYPRLAND_FORCE_SOFTWARE=" <<<"${LAST_STDOUT}"; then
    record FAIL "env3: HYPRLAND_FORCE_SOFTWARE not exported on the d3d12 path" "found it in: ${LAST_STDOUT}"
  else
    record PASS "env3: HYPRLAND_FORCE_SOFTWARE not exported on the d3d12 path" "absent"
  fi

  local export_count
  export_count="$(grep -c '^EXPORT ' <<<"${LAST_STDOUT}" || true)"
  if [[ "${export_count}" -eq 8 ]]; then
    record PASS "env3: exactly 8 EXPORT lines (3 common + 5 GPU)" "count=${export_count}"
  else
    record FAIL "env3: exactly 8 EXPORT lines (3 common + 5 GPU)" "count=${export_count}, stdout=${LAST_STDOUT}"
  fi

  assert_no_generated_config "env3-d3d12"
}

# ---------------------------------------------------------------------------
# WSLDESK_MODE override: skips the query entirely (no ACTION line), uses
# the override value verbatim.
# ---------------------------------------------------------------------------

test_mode_override() {
  run_launcher "mode-override" WAYLAND_DISPLAY=wayland-0 WSLDESK_MODE=2560x1440@144

  if grep -qxF "EXPORT AQ_WAYLAND_MODE=2560x1440@144" <<<"${LAST_STDOUT}"; then
    record PASS "WSLDESK_MODE override: exported verbatim" "present"
  else
    record FAIL "WSLDESK_MODE override: exported verbatim" "stdout=${LAST_STDOUT}"
  fi

  if grep -qF "ACTION query the Windows primary display's real mode" <<<"${LAST_STDOUT}"; then
    record FAIL "WSLDESK_MODE override: query skipped entirely" "an ACTION line for the query still appeared"
  else
    record PASS "WSLDESK_MODE override: query skipped entirely" "no query ACTION line"
  fi
}

# ---------------------------------------------------------------------------
# Cursor-marker probe (the plan's named trap for Task 13: `strings | grep -c`,
# never `grep -q`, so a large real binary can't SIGPIPE it into a false
# "not found"). WSLDESK_TEST_LIBAQUAMARINE is the launcher's own test hook.
# ---------------------------------------------------------------------------

test_cursor_probe_no_marker() {
  # /usr/bin/ls: a real, ordinary binary with no aq-dumb-wayland string in
  # it — proves the absent-marker path resolves to the software fallback
  # without erroring.
  run_launcher "cursor-no-marker" WAYLAND_DISPLAY=wayland-0 WSLDESK_TEST_LIBAQUAMARINE=/usr/bin/ls

  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "cursor probe (no marker): exits 0" "exit=${LAST_EXIT}"
  else
    record FAIL "cursor probe (no marker): exits 0" "exit=${LAST_EXIT} stderr=${LAST_STDERR}"
  fi

  if grep -qF "software cursor fallback" <<<"${LAST_STDERR}"; then
    record PASS "cursor probe (no marker): falls back to software cursor" "log line present"
  else
    record FAIL "cursor probe (no marker): falls back to software cursor" "stderr=${LAST_STDERR}"
  fi

  if grep -qF "software-cursor fallback" <<<"${LAST_STDOUT}"; then
    record PASS "cursor probe (no marker): config ACTION reflects the fallback" "present"
  else
    record FAIL "cursor probe (no marker): config ACTION reflects the fallback" "stdout=${LAST_STDOUT}"
  fi
}

test_cursor_probe_real_marker() {
  local real_lib="${REPO_ROOT}/build/prefix/lib/libaquamarine.so.0.14.0"
  if [[ ! -f "${real_lib}" ]]; then
    record SKIP "cursor probe (real Task 10 artifact)" "${real_lib} not built in this checkout"
    return 0
  fi

  # This is a genuine, non-mocked exercise of the trap: libaquamarine.so
  # is a real ~26MB shared library, so `strings` on it produces a large
  # stream — exactly the shape of input that would SIGPIPE a `grep -q`
  # version of this probe on an early match. grep -c has to drain the
  # whole stream to produce a count, so it can't short-circuit the pipe.
  run_launcher "cursor-real-marker" WAYLAND_DISPLAY=wayland-0 WSLDESK_TEST_LIBAQUAMARINE="${real_lib}"

  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "cursor probe (real Task 10 artifact): exits 0, no SIGPIPE" "exit=${LAST_EXIT}"
  else
    record FAIL "cursor probe (real Task 10 artifact): exits 0, no SIGPIPE" "exit=${LAST_EXIT} stderr=${LAST_STDERR}"
  fi

  if grep -qF "marker found in libaquamarine — hardware cursor" <<<"${LAST_STDERR}"; then
    record PASS "cursor probe (real Task 10 artifact): marker detected" "log line present"
  else
    record FAIL "cursor probe (real Task 10 artifact): marker detected" "stderr=${LAST_STDERR}"
  fi

  if grep -qxF "ACTION write ${LAST_HOME}/.config/hypr/wsl-generated.conf (monitor = WAYLAND-1, 1920x1080@60, 0x0, 1; hardware cursor)" <<<"${LAST_STDOUT}"; then
    record PASS "cursor probe (real Task 10 artifact): config ACTION reflects hardware cursor" "present"
  else
    record FAIL "cursor probe (real Task 10 artifact): config ACTION reflects hardware cursor" "stdout=${LAST_STDOUT}"
  fi
}

# ---------------------------------------------------------------------------
# Step 3 (/tmp/.X11-unix) branch coverage — the launcher's REAL
# classify_x11_unix()/fix_x11_unix_*() functions, exercised via
# WSLDESK_TEST_X11DIR (the launcher's own test-only override, see its
# header) against scratch paths under SCRATCH_BASE. Never the real, live
# /tmp/.X11-unix — see the safety-net check at the bottom of this file.
#
# The genuine Ubuntu 26.04+ layout (a real read-only tmpfs MOUNT stacked
# by WSLg) can't be reproduced here without root; chmod 555 on a
# plain owned directory is the closest unprivileged stand-in — it makes
# `[[ -w ]]` false exactly like a read-only mount would, so it exercises
# the same classify_x11_unix() branch and the same dry-run ACTION lines,
# even though fix_x11_unix_not_writable()'s actual `mount` calls (gated
# behind is_dry_run and never reached here) are review-only.
# ---------------------------------------------------------------------------

test_x11_unix_symlink() {
  local base="${SCRATCH_BASE}/x11-symlink-fixture"
  mkdir -p -- "${base}/target"
  ln -s -- "${base}/target" "${base}/x11-unix"

  run_launcher "x11-symlink" WAYLAND_DISPLAY=wayland-0 WSLDESK_TEST_X11DIR="${base}/x11-unix"

  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "x11-unix (symlink layout): exits 0" "exit=${LAST_EXIT}"
  else
    record FAIL "x11-unix (symlink layout): exits 0" "exit=${LAST_EXIT} stderr=${LAST_STDERR}"
  fi

  if grep -qF "ACTION remove the symlink ${base}/x11-unix -> ${base}/target" <<<"${LAST_STDOUT}"; then
    record PASS "x11-unix (symlink layout): announces removing the symlink" "present"
  else
    record FAIL "x11-unix (symlink layout): announces removing the symlink" "stdout=${LAST_STDOUT}"
  fi

  if grep -qF "ACTION sudo -n mount --bind ${base}/target ${base}/x11-unix" <<<"${LAST_STDOUT}"; then
    record PASS "x11-unix (symlink layout): announces the rebind" "present"
  else
    record FAIL "x11-unix (symlink layout): announces the rebind" "stdout=${LAST_STDOUT}"
  fi
}

test_x11_unix_missing() {
  local target="${SCRATCH_BASE}/x11-missing-fixture/x11-unix"
  mkdir -p -- "$(dirname -- "${target}")"
  # deliberately not created — this is the "absent" branch

  run_launcher "x11-missing" WAYLAND_DISPLAY=wayland-0 WSLDESK_TEST_X11DIR="${target}"

  if grep -qF "ACTION sudo -n mkdir -m 1777 ${target}" <<<"${LAST_STDOUT}"; then
    record PASS "x11-unix (absent): announces mkdir -m 1777" "present"
  else
    record FAIL "x11-unix (absent): announces mkdir -m 1777" "stdout=${LAST_STDOUT}"
  fi

  if [[ ! -e "${target}" ]]; then
    record PASS "x11-unix (absent): dry run created nothing" "still absent"
  else
    record FAIL "x11-unix (absent): dry run created nothing" "unexpectedly exists"
  fi
}

test_x11_unix_wrong_perm() {
  local target="${SCRATCH_BASE}/x11-wrong-perm-fixture/x11-unix"
  mkdir -p -- "${target}"
  chmod 700 -- "${target}"

  run_launcher "x11-wrong-perm" WAYLAND_DISPLAY=wayland-0 WSLDESK_TEST_X11DIR="${target}"

  if grep -qF "ACTION sudo -n chmod 1777 ${target} (currently mode 700)" <<<"${LAST_STDOUT}"; then
    record PASS "x11-unix (writable, wrong mode): announces chmod 1777" "present"
  else
    record FAIL "x11-unix (writable, wrong mode): announces chmod 1777" "stdout=${LAST_STDOUT}"
  fi

  local mode_after
  mode_after="$(stat -c '%a' -- "${target}" 2>/dev/null || true)"
  if [[ "${mode_after}" == "700" ]]; then
    record PASS "x11-unix (writable, wrong mode): dry run left mode untouched" "still 700"
  else
    record FAIL "x11-unix (writable, wrong mode): dry run left mode untouched" "mode is now ${mode_after}"
  fi
}

test_x11_unix_not_writable() {
  local target="${SCRATCH_BASE}/x11-not-writable-fixture/x11-unix"
  mkdir -p -- "${target}"
  # Mock TWO WSLg sockets (X0, plus X1 as if a second X server were also
  # running) so the preserve-and-rebind logic is exercised for more than
  # one entry — this is the regression case for the bug fixed in review:
  # the fix used to hardcode "X0" and silently drop everything else.
  : >"${target}/X0"
  : >"${target}/X1"
  # No write bit even for the owner: the closest unprivileged stand-in for
  # a read-only MOUNT — see the section comment above.
  chmod 555 -- "${target}"

  run_launcher "x11-not-writable" WAYLAND_DISPLAY=wayland-0 WSLDESK_TEST_X11DIR="${target}"

  if grep -qF "ACTION sudo -n mount --bind ${target} " <<<"${LAST_STDOUT}"; then
    record PASS "x11-unix (not writable): announces preserving existing sockets" "present"
  else
    record FAIL "x11-unix (not writable): announces preserving existing sockets" "stdout=${LAST_STDOUT}"
  fi

  if grep -qF "ACTION sudo -n mount -t tmpfs -o mode=1777 tmpfs ${target}" <<<"${LAST_STDOUT}"; then
    record PASS "x11-unix (not writable): announces stacking a writable tmpfs" "present"
  else
    record FAIL "x11-unix (not writable): announces stacking a writable tmpfs" "stdout=${LAST_STDOUT}"
  fi

  if grep -qF "ACTION sudo -n mount --bind <preserve-dir>/X0 ${target}/X0" <<<"${LAST_STDOUT}"; then
    record PASS "x11-unix (not writable, multi-socket): announces binding X0 back in" "present"
  else
    record FAIL "x11-unix (not writable, multi-socket): announces binding X0 back in" "stdout=${LAST_STDOUT}"
  fi

  if grep -qF "ACTION sudo -n mount --bind <preserve-dir>/X1 ${target}/X1" <<<"${LAST_STDOUT}"; then
    record PASS "x11-unix (not writable, multi-socket): announces binding X1 back in too" "present"
  else
    record FAIL "x11-unix (not writable, multi-socket): announces binding X1 back in too" "stdout=${LAST_STDOUT}"
  fi

  if grep -qF "nothing found under ${target} to preserve" <<<"${LAST_STDOUT}"; then
    record FAIL "x11-unix (not writable): does not claim nothing to preserve" "found the empty-case line even though X0/X1 exist: ${LAST_STDOUT}"
  else
    record PASS "x11-unix (not writable): does not claim nothing to preserve" "absent, as expected with X0/X1 present"
  fi

  chmod 700 -- "${target}" 2>/dev/null || true
}

test_x11_unix_ok() {
  local target="${SCRATCH_BASE}/x11-ok-fixture/x11-unix"
  mkdir -p -- "${target}"
  chmod 1777 -- "${target}"

  run_launcher "x11-ok" WAYLAND_DISPLAY=wayland-0 WSLDESK_TEST_X11DIR="${target}"

  if grep -qF "already a real, writable 1777 dir" <<<"${LAST_STDERR}"; then
    record PASS "x11-unix (already correct): logs nothing-to-fix" "present"
  else
    record FAIL "x11-unix (already correct): logs nothing-to-fix" "stderr=${LAST_STDERR}"
  fi

  if grep -qF "${target}" <<<"${LAST_STDOUT}"; then
    record FAIL "x11-unix (already correct): no fix ACTION announced" "found target path in stdout: ${LAST_STDOUT}"
  else
    record PASS "x11-unix (already correct): no fix ACTION announced" "target path absent from stdout"
  fi
}

# ---------------------------------------------------------------------------

main() {
  test_env1_no_wayland_display
  test_env2_llvmpipe_path
  test_env3_d3d12_path
  test_mode_override
  test_cursor_probe_no_marker
  test_cursor_probe_real_marker
  test_x11_unix_symlink
  test_x11_unix_missing
  test_x11_unix_wrong_perm
  test_x11_unix_not_writable
  test_x11_unix_ok

  if [[ -e "${REAL_GENERATED_CONF}" ]]; then
    if [[ "$(cat -- "${REAL_GENERATED_CONF}")" == "${REAL_CONF_BEFORE}" ]]; then
      record PASS "real \$HOME/.config/hypr/wsl-generated.conf untouched" "unchanged"
    else
      record FAIL "real \$HOME/.config/hypr/wsl-generated.conf untouched" "content changed — this test script wrote to the real HOME"
    fi
  elif [[ -z "${REAL_CONF_BEFORE}" ]]; then
    record PASS "real \$HOME/.config/hypr/wsl-generated.conf untouched" "still absent, as before"
  fi

  print_summary
  exit "${OVERALL_RC}"
}

main "$@"
