#!/usr/bin/env bash
# Deviation from global-constraints.md's `set -euo pipefail` default: like
# tests/launcher-dryrun.sh, tests/launcher-sway-dryrun.sh,
# tests/launcher-x11shim-dryrun.sh and tools/parity-rig/e2e.sh, this script
# runs many independent assertions and keeps going past individual failures so
# the summary at the end is complete — `-e` would abort the whole battery at
# the first FAIL.
set -uo pipefail

# launcher-kwin-dryrun.sh — the KWin sibling of the other three launcher
# suites: exercises integration/launcher/kwin-wsl's dry-run contract
# (WSLDESK_DRY_RUN=1: one `EXPORT name=value` line per env var it would set,
# one `ACTION <desc>` line per side effect, nothing side-effectful happens,
# exit 0), per Task 3 of
# docs/superpowers/plans/2026-08-13-kwin-adapter-v1.md.
#
# WHAT IS ACTUALLY BEING PROTECTED HERE, in order of how badly it fails when
# it breaks:
#
#   1. THE `-s` SOCKET NAME. KWin's own default socket is literally
#      `wayland-0` (`kwin_wayland --help`), so a launcher that stops passing
#      `-s` does not fail — it quietly serves a name a live desktop session
#      can already hold, and the collision is silent on both sides. Section 2
#      asserts the flag, the name, and that the exported WAYLAND_DISPLAY is
#      the same string; section 1 asserts the launcher REFUSES rather than
#      picking a different name when its own is taken.
#   2. THE REST OF THE ARGV. `--xwayland` (v1 ships no X11 because KWin spawns
#      Xwayland without `-shm`), `--drm`/`--virtual`/`--wayland-fd` (each
#      selects a different backend entirely) and `--exit-with-session` (see
#      section 5) are all invisible until a real WSLg box. So is the ABSENCE of
#      `--no-lockscreen`, and worse than invisible: without it KWin's screen
#      locker is live, its greeter cannot run in this scope, and 6 measured runs
#      out of 6 ended with the compositor, the session AND the launcher killed
#      by SIGUSR1 (Task 4). Its neighbour `--no-global-shortcuts` is asserted
#      ABSENT for the opposite reason — nothing observable changes when it is
#      passed, so it is a line nobody has watched take effect. The normal case
#      asserts the WHOLE argv string, exactly, and then each flag again on its
#      own so a failure says WHICH part broke.
#   3. THE FOUR EMPTY NAMESPACES. KWin auto-selects its compositing path from
#      what the host advertises, so this family's whole claim is that it
#      selects NOTHING: no KWIN_*, no AQ_*, no HYPRLAND_*, no WLR_*. A leaked
#      variable would be a spec violation that nothing else notices.
#   4. THE XDG_CONFIG_DIRS PREPEND. Getting it wrong in the direction that
#      REPLACES rather than prepends silently drops /etc/xdg for every
#      application started in the session.
#
# Sections 7 and 8 are NOT dry runs despite this file's name, for the reason
# the other two suites give about their own equivalents: they share every piece
# of the isolation machinery here, and the guard they check
# (refuse-to-run-ourselves) is a precondition failure that fires identically in
# both modes. Nothing in them starts a compositor: the guard runs before the
# socket is picked and before any spawn, and each of them also points
# WSLDESK_TEST_KWIN at a path that does not exist, so a regression that got
# past the guard would fail to exec rather than leave a KWin behind.
#
# WHAT THIS SUITE CANNOT PROVE, named here rather than discovered later. Three
# of the guards it checks are ANNOUNCEMENT-ONLY: the suite reads the dry-run
# contract, so it can prove the launcher SAYS the right thing and never that
# the behaviour behind it is right. Deleting the real code under each one
# leaves EVERY check in this suite green — measured, not assumed
# (task3-evidence/mutation-battery.txt, the LIMIT section, taken when the suite
# had 91 checks; Task 4 added two more and the three gaps below are unchanged
# by them):
#
#   * the TERM-the-child teardown ordering (`terminate_kwin` may signal the
#     wrapper instead and nothing here notices) — Task 2 measured that a TERM
#     to the wrapper orphans both the daemon and the compositor to PID 1;
#     Task 5's e2e owns the standing check.
#   * `QT_FORCE_STDERR_LOGGING=1` in the compositor's environment (the export
#     can go while the spawn line still names it) — NOT covered anywhere
#     automated yet; Task 5 should assert a line KWin is known to print, never
#     log-non-empty.
#   * the private bus' address hand-back (the `set_env` can go while the ACTION
#     still promises it) — covered by the live probe's private arm, which reads
#     the SESSION's own DBUS_SESSION_BUS_ADDRESS.
#
# Behaviour is measured by tools/parity-rig/run-kwin.sh, by the live launcher
# probe in task3-evidence/, and by Task 5's suite. This file is the CONTRACT's
# test, and the distinction is load-bearing rather than pedantic.
#
# Every invocation runs the launcher under `env -i` with a minimal fixed PATH,
# a fresh scratch HOME, a fresh scratch XDG_RUNTIME_DIR and a fresh scratch
# WSLDESK_HOME (never the real ones) — this is what makes the mocked
# environment isolated rather than merely assumed to be. The final section
# verifies the real XDG_RUNTIME_DIR (which on a developer box holds a LIVE
# desktop's socket) and the real ~/.config/kwinrc were not touched by any of
# it.

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" >/dev/null 2>&1 && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." >/dev/null 2>&1 && pwd)"
LAUNCHER="${REPO_ROOT}/integration/launcher/kwin-wsl"
COMMON_SH="${REPO_ROOT}/integration/launcher/wsl-common.sh"

# What the launcher ships as defaults. Asserted, not re-derived from the
# launcher: a test that reads its expectations out of the file under test
# cannot notice that file changing.
DEFAULT_KWIN="/usr/bin/kwin_wayland"
WINDOW_TITLE_PATTERN="KDE Wayland Compositor*"
XDG_CONFIG_DIRS_DEFAULT="/etc/xdg"
# wsl-common.sh's dry-run stand-in for the Windows display mode.
DRY_RUN_MODE="1920x1080@60"
DRY_RUN_GEOMETRY="1920x1080"

log() { echo "[launcher-kwin-dryrun] $*" >&2; }
err() { echo "[launcher-kwin-dryrun] $*" >&2; }

# ---------------------------------------------------------------------------
# Result tracking (same shape as the other three suites)
# ---------------------------------------------------------------------------

RESULT_NAMES=()
RESULT_STATUS=()
RESULT_EVIDENCE=()
OVERALL_RC=0

record() {
  local status="$1" name="$2" evidence="$3"
  # An empty evidence string is a FAIL that names itself — family 6's
  # hardening, carried forward: a check that passes while saying nothing is a
  # check nobody can audit.
  if [[ -z "${evidence}" ]]; then
    status="FAIL"
    evidence="(this check recorded an EMPTY evidence string — the check itself is broken)"
  fi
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
  echo "================= launcher-kwin-dryrun.sh summary =================" >&2
  local i pass_n=0 fail_n=0 skip_n=0
  for i in "${!RESULT_NAMES[@]}"; do
    printf '%-70s %-5s %s\n' "${RESULT_NAMES[$i]}" "${RESULT_STATUS[$i]}" "${RESULT_EVIDENCE[$i]}" >&2
    case "${RESULT_STATUS[$i]}" in
      PASS) pass_n=$((pass_n + 1)) ;;
      SKIP) skip_n=$((skip_n + 1)) ;;
      *) fail_n=$((fail_n + 1)) ;;
    esac
  done
  echo "===================================================================" >&2
  if [[ "${OVERALL_RC}" -eq 0 ]]; then
    log "ALL CHECKS PASSED (${pass_n} passed, ${skip_n} skipped)"
  else
    err "SOME CHECKS FAILED (${pass_n} passed, ${fail_n} failed, ${skip_n} skipped)"
  fi
}

# ---------------------------------------------------------------------------
# Fixtures + isolated invocation
# ---------------------------------------------------------------------------

SCRATCH_BASE="$(mktemp -d)"
# shellcheck disable=SC2317  # only called via the trap below; false positive
# on this script's size (same class as the other suites' disables).
cleanup() { rm -rf -- "${SCRATCH_BASE}"; }
trap cleanup EXIT

# make_wsldesk_home <label> [with-kwinrc|no-kwinrc] — a scratch WSLDESK_HOME,
# optionally carrying the cascaded config file the launcher looks for. The
# CONTENT does not matter to this launcher (KConfig reads it, not us); its
# EXISTENCE is what decides whether XDG_CONFIG_DIRS is prepended at all.
FIXTURE_WSLDESK_HOME=""

make_wsldesk_home() {
  local label="$1" mode="${2:-with-kwinrc}"
  FIXTURE_WSLDESK_HOME="${SCRATCH_BASE}/wsldesk-${label}"
  rm -rf -- "${FIXTURE_WSLDESK_HOME}"
  mkdir -p -- "${FIXTURE_WSLDESK_HOME}"
  # A COMPLETE pack by default: kwinrc gates the prepend, kxkbrc carries the
  # only setting the pack has, and the launcher warns when one is there without
  # the other. Shipping only kwinrc here would fire that warning in every test
  # and leave it untested by contrast.
  case "${mode}" in
  with-kwinrc)
    mkdir -p -- "${FIXTURE_WSLDESK_HOME}/kwin"
    printf '[Windows]\nPlacement=Centered\n' >"${FIXTURE_WSLDESK_HOME}/kwin/kwinrc"
    printf '[Layout]\nLayoutList=wsl\nVariantList=super\n' >"${FIXTURE_WSLDESK_HOME}/kwin/kxkbrc"
    ;;
  kwinrc-only)
    mkdir -p -- "${FIXTURE_WSLDESK_HOME}/kwin"
    printf '[Windows]\nPlacement=Centered\n' >"${FIXTURE_WSLDESK_HOME}/kwin/kwinrc"
    ;;
  esac
}

LAST_STDOUT=""
LAST_STDERR=""
LAST_EXIT=0
LAST_HOME=""
LAST_RUNTIME=""
RUNTIME_BEFORE=""

# snapshot_dir <dir> — every entry as name:inode:mtime, sorted. The same shape
# the real-XDG_RUNTIME_DIR guard at the end of this file uses, and for the same
# reason: it catches a file created, replaced or removed, and unlike a
# `find -newer` comparison it does not quietly depend on two operations landing
# in different clock ticks.
snapshot_dir() {
  find "$1" -mindepth 1 -maxdepth 1 -printf '%f:%i:%T@\n' 2>/dev/null | sort || true
}

# run_launcher <label> [VAR=VAL ...] [-- <launcher args>] — runs the launcher
# under `env -i` with a minimal PATH, and a fresh scratch HOME, XDG_RUNTIME_DIR
# and WSLDESK_HOME unique to <label>. Captures stdout/stderr/exit.
# make_xkb_home <label> <both|symbols-only|rules-only|none> — the USER-TREE half
# of the keymap. ALWAYS pair it with an explicit make_wsldesk_home for the same
# label: FIXTURE_WSLDESK_HOME is a global that SURVIVES between tests, so a test
# that does not set it inherits whatever the previous one left and its result
# depends on test order. That is not hypothetical — the export-count assertion
# below read 2 instead of 3 the first time, because these tests had inherited a
# deliberately kwinrc-less fixture from the test before them.
#
# Planted in the scratch HOME that run_launcher will use for the same label. The launcher resolves these from $XDG_CONFIG_HOME/xkb, and this
# suite runs with `env -i` and no XDG_CONFIG_HOME, so they land under
# $HOME/.config/xkb — which is exactly the path a real install uses.
#
# Both files must be readable for the export; the partial cases are not
# theoretical, because the rules file is the one path this project ships that a
# user may already own and must merge by hand instead of copying.
make_xkb_home() {
  local label="$1" mode="$2"
  local home="${SCRATCH_BASE}/${label}-home"
  rm -rf -- "${home}/.config/xkb"
  mkdir -p -- "${home}/.config/xkb/symbols" "${home}/.config/xkb/rules"
  case "${mode}" in
  both | symbols-only)
    printf 'default partial\nxkb_symbols "super" { include "us(basic)" };\n' \
      >"${home}/.config/xkb/symbols/wsl"
    ;;
  esac
  case "${mode}" in
  both | rules-only)
    printf '! include %%S/evdev\n\n! option = symbols\n  wsl:fkeys = +wsl(fkeys)\n' \
      >"${home}/.config/xkb/rules/evdev"
    ;;
  rules-unmapped)
    # Readable, valid, and WITHOUT our mapping — what a user who already owned
    # this file and never merged our two lines actually has.
    printf '! include %%S/evdev\n' >"${home}/.config/xkb/rules/evdev"
    printf 'default partial\nxkb_symbols "super" { include "us(basic)" };\n' \
      >"${home}/.config/xkb/symbols/wsl"
    ;;
  esac
}

run_launcher() {
  local label="$1"
  shift
  LAST_HOME="${SCRATCH_BASE}/${label}-home"
  LAST_RUNTIME="${SCRATCH_BASE}/${label}-run"
  mkdir -p -- "${LAST_HOME}" "${LAST_RUNTIME}"
  [[ -n "${FIXTURE_WSLDESK_HOME}" ]] || make_wsldesk_home "${label}"
  local out_file="${SCRATCH_BASE}/${label}.stdout"
  local err_file="${SCRATCH_BASE}/${label}.stderr"

  local -a envs=()
  while [[ $# -gt 0 && "$1" != "--" ]]; do
    envs+=("$1")
    shift
  done
  [[ "${1:-}" == "--" ]] && shift

  # Taken immediately before the launcher runs, so assert_no_side_effects
  # compares against the runtime dir as the launcher found it.
  RUNTIME_BEFORE="$(snapshot_dir "${LAST_RUNTIME}")"

  env -i \
    PATH="/usr/bin:/bin" \
    HOME="${LAST_HOME}" \
    USER="${USER:-tester}" \
    XDG_RUNTIME_DIR="${LAST_RUNTIME}" \
    WSLDESK_HOME="${FIXTURE_WSLDESK_HOME}" \
    WSLDESK_DRY_RUN=1 \
    "${envs[@]}" \
    "${LAUNCHER}" "$@" >"${out_file}" 2>"${err_file}"
  LAST_EXIT=$?

  LAST_STDOUT="$(cat -- "${out_file}")"
  LAST_STDERR="$(cat -- "${err_file}")"
}

# announced_socket — the per-run socket name out of the run's own output. It
# carries the launcher's pid, so an "exact argv" assertion has to read it back
# rather than hardcode it; everything else in the line is still compared
# byte-for-byte.
announced_socket() {
  grep -oE 'wsl-kwin-[0-9]+' <<<"${LAST_STDOUT}" | head -1
}

# spawn_line — the one ACTION line carrying the compositor's argv.
spawn_line() {
  grep -m1 '^ACTION spawn ' <<<"${LAST_STDOUT}"
}

# spawn_argv — just the argv, i.e. what is between `ACTION spawn ` and the
# trailing parenthetical. Compared as a whole string by the exact-argv check.
spawn_argv() {
  local line
  line="$(spawn_line)"
  line="${line#ACTION spawn }"
  printf '%s' "${line%% (QT_FORCE_STDERR_LOGGING*}"
}

# assert_no_side_effects <label> — the dry-run contract's central promise, in
# the three places this launcher could break it.
assert_no_side_effects() {
  local label="$1" leftovers runtime_after
  leftovers="$(find "${LAST_RUNTIME}" -mindepth 1 -maxdepth 1 -name 'wsl-kwin-*' -printf '%f ' 2>/dev/null || true)"
  if [[ -z "${leftovers}" ]]; then
    record PASS "${label}: dry run created no Wayland socket" "nothing matching wsl-kwin-* in the scratch XDG_RUNTIME_DIR"
  else
    record FAIL "${label}: dry run created no Wayland socket" "found: ${leftovers}"
  fi

  runtime_after="$(snapshot_dir "${LAST_RUNTIME}")"
  if [[ "${runtime_after}" == "${RUNTIME_BEFORE}" ]]; then
    record PASS "${label}: dry run left the runtime dir untouched" "name, inode and mtime identical before/after the run"
  else
    record FAIL "${label}: dry run left the runtime dir untouched" "before: ${RUNTIME_BEFORE} after: ${runtime_after}"
  fi

  # The promise that matters most to a KDE user: we never write their kwinrc.
  # KWin itself authors one on a real run (measured, and documented in the
  # launcher header and the uninstall inventory) — but a DRY run must not
  # produce one, and this launcher must never write one on any path.
  if [[ -e "${LAST_HOME}/.config/kwinrc" ]]; then
    record FAIL "${label}: dry run wrote no kwinrc into the scratch HOME" "found ${LAST_HOME}/.config/kwinrc"
  else
    record PASS "${label}: dry run wrote no kwinrc into the scratch HOME" "no .config/kwinrc under the scratch HOME"
  fi
}

# ---------------------------------------------------------------------------
# Safety net: whatever the isolation above does or does not achieve, this suite
# must not disturb the real XDG_RUNTIME_DIR (it holds this machine's LIVE
# desktop socket) or the real ~/.config/kwinrc.
# ---------------------------------------------------------------------------

REAL_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
REAL_RUNTIME_BEFORE="$(find "${REAL_RUNTIME_DIR}" -mindepth 1 -maxdepth 1 -name 'wayland-*' -o -mindepth 1 -maxdepth 1 -name 'wsl-kwin-*' 2>/dev/null | sort || true)"
REAL_KWINRC="${HOME}/.config/kwinrc"
REAL_KWINRC_BEFORE="absent"
[[ -e "${REAL_KWINRC}" ]] && REAL_KWINRC_BEFORE="present:$(stat -c '%i:%Y' -- "${REAL_KWINRC}" 2>/dev/null || echo unknown)"

# ---------------------------------------------------------------------------
# 1. Refusals — every one of them fires in dry-run mode too, because an
# environment that cannot support a session is a precondition failure, not a
# side effect being simulated.
# ---------------------------------------------------------------------------

test_refuse_without_wayland_display() {
  make_wsldesk_home "no-wl"
  run_launcher "refuse-no-wayland-display"

  if [[ "${LAST_EXIT}" -ne 0 ]]; then
    record PASS "refuse: nonzero exit without WAYLAND_DISPLAY" "exit=${LAST_EXIT}"
  else
    record FAIL "refuse: nonzero exit without WAYLAND_DISPLAY" "expected nonzero exit, got 0"
  fi
  if grep -q "WAYLAND_DISPLAY is not set" <<<"${LAST_STDERR}"; then
    record PASS "refuse: clear error message" "stderr mentions WAYLAND_DISPLAY"
  else
    record FAIL "refuse: clear error message" "stderr was: ${LAST_STDERR}"
  fi
  if grep -q "^\[kwin-wsl\] " <<<"${LAST_STDERR}"; then
    record PASS "refuse: diagnostics are tagged [kwin-wsl]" "wsl-common.sh honored WSLDESK_LOG_TAG"
  else
    record FAIL "refuse: diagnostics are tagged [kwin-wsl]" "stderr was: ${LAST_STDERR}"
  fi
  if [[ -z "${LAST_STDOUT}" ]]; then
    record PASS "refuse: no EXPORT/ACTION lines on refusal" "stdout empty"
  else
    record FAIL "refuse: no EXPORT/ACTION lines on refusal" "stdout was: ${LAST_STDOUT}"
  fi
}

test_refuse_without_xdg_runtime_dir() {
  make_wsldesk_home "no-runtime"
  local out rc
  out="$(env -i PATH="/usr/bin:/bin" HOME="${SCRATCH_BASE}/no-runtime-home" USER="${USER:-tester}" \
    WSLDESK_HOME="${FIXTURE_WSLDESK_HOME}" WSLDESK_DRY_RUN=1 WAYLAND_DISPLAY=wayland-0 \
    "${LAUNCHER}" 2>&1)"
  rc=$?

  if [[ "${rc}" -ne 0 ]] && grep -q "XDG_RUNTIME_DIR is not set" <<<"${out}"; then
    record PASS "refuse: no XDG_RUNTIME_DIR (nowhere to put the socket)" "exit=${rc}, message names the variable"
  else
    record FAIL "refuse: no XDG_RUNTIME_DIR (nowhere to put the socket)" "exit=${rc} output=${out}"
  fi
  if ! grep -q "^ACTION " <<<"${out}"; then
    record PASS "refuse: no XDG_RUNTIME_DIR announces nothing" "no ACTION line"
  else
    record FAIL "refuse: no XDG_RUNTIME_DIR announces nothing" "output=${out}"
  fi
}

test_refuse_malformed_geometry() {
  make_wsldesk_home "bad-geom"
  # A refresh rate is the tempting mistake: WSLDESK_MODE takes WxH@Hz, and
  # KWin's --width/--height take pixels.
  run_launcher "bad-geom" WAYLAND_DISPLAY=wayland-0 WSLDESK_KWIN_GEOMETRY=1920x1080@60

  if [[ "${LAST_EXIT}" -ne 0 ]]; then
    record PASS "refuse: malformed WSLDESK_KWIN_GEOMETRY" "exit=${LAST_EXIT}"
  else
    record FAIL "refuse: malformed WSLDESK_KWIN_GEOMETRY" "expected nonzero exit, got 0"
  fi
  if grep -q "is not in WxH form" <<<"${LAST_STDERR}" && grep -q "WSLDESK_MODE" <<<"${LAST_STDERR}"; then
    record PASS "refuse: malformed geometry names the expected form AND the variable that does take a rate" "stderr says WxH and points at WSLDESK_MODE"
  else
    record FAIL "refuse: malformed geometry names the expected form AND the variable that does take a rate" "stderr=${LAST_STDERR}"
  fi
}

test_refuse_nesting() {
  make_wsldesk_home "nesting"
  run_launcher "nesting" WAYLAND_DISPLAY=wsl-kwin-4242

  if [[ "${LAST_EXIT}" -ne 0 ]]; then
    record PASS "refuse: nesting inside a session this launcher started" "exit=${LAST_EXIT}"
  else
    record FAIL "refuse: nesting inside a session this launcher started" "expected nonzero exit, got 0"
  fi
  if grep -q "nest a second kwin_wayland inside the first" <<<"${LAST_STDERR}"; then
    record PASS "refuse: nesting says what would have happened" "stderr explains the stacking"
  else
    record FAIL "refuse: nesting says what would have happened" "stderr=${LAST_STDERR}"
  fi
}

# run_with_pretaken <label> <suffix> — the socket-name-taken cases. Sets the
# globals PRETAKEN_RC / PRETAKEN_OUT / PRETAKEN_STDOUT rather than printing
# them: a command substitution STRIPS NUL BYTES, so the obvious
# `printf '%s\0%s' "${rc}" "${out}"` trick for returning two values silently
# glues them into one string — which is exactly what the first version of this
# helper did, and it turned two real refusal checks into unreadable garbage.
#
# The name the launcher picks is `wsl-kwin-$$`, i.e. its OWN pid, which this
# suite cannot know in advance. `bash -c '... ; exec launcher'` solves it
# exactly: exec REPLACES the shell, so the launcher inherits the very pid whose
# socket name the shell just created.
PRETAKEN_RC=0
PRETAKEN_OUT=""
PRETAKEN_STDOUT=""

run_with_pretaken() {
  local label="$1" suffix="$2"
  make_wsldesk_home "${label}"
  local home="${SCRATCH_BASE}/${label}-home" rundir="${SCRATCH_BASE}/${label}-run"
  mkdir -p -- "${home}" "${rundir}"
  local out_file="${SCRATCH_BASE}/${label}.stdout"
  # shellcheck disable=SC2016 # $$ and $XDG_RUNTIME_DIR must expand in the
  # INNER shell — that is the whole point: its pid becomes the launcher's.
  env -i PATH="/usr/bin:/bin" HOME="${home}" USER="${USER:-tester}" \
    XDG_RUNTIME_DIR="${rundir}" WSLDESK_HOME="${FIXTURE_WSLDESK_HOME}" \
    WSLDESK_DRY_RUN=1 WAYLAND_DISPLAY=wayland-0 LAUNCHER="${LAUNCHER}" SUFFIX="${suffix}" \
    bash -c ': >"${XDG_RUNTIME_DIR}/wsl-kwin-$$${SUFFIX}"; exec "${LAUNCHER}"' \
    >"${out_file}" 2>"${SCRATCH_BASE}/${label}.stderr"
  PRETAKEN_RC=$?
  PRETAKEN_STDOUT="$(cat -- "${out_file}")"
  PRETAKEN_OUT="${PRETAKEN_STDOUT}$(cat -- "${SCRATCH_BASE}/${label}.stderr")"
}

test_refuse_socket_name_taken() {
  local rc out
  # The socket file itself.
  run_with_pretaken "taken-sock" ""
  rc="${PRETAKEN_RC}"
  out="${PRETAKEN_OUT}"
  if [[ "${rc}" -ne 0 ]] && grep -q "already taken" <<<"${out}"; then
    record PASS "refuse: the per-run socket name is already taken (socket file)" "exit=${rc}, message says already taken"
  else
    record FAIL "refuse: the per-run socket name is already taken (socket file)" "exit=${rc} output=${out}"
  fi
  if grep -q "Refusing to pick another name" <<<"${out}"; then
    record PASS "refuse: taken socket does NOT walk up to the next name" "stderr refuses to pick another name rather than incrementing"
  else
    record FAIL "refuse: taken socket does NOT walk up to the next name" "output=${out}"
  fi
  # A refusal must announce NOTHING AT ALL, not merely no spawn. This one is
  # the reason the socket pick runs with the other preconditions rather than at
  # the plan's step 5: at step 5 the launcher had already emitted an EXPORT
  # line AND — worse — backgrounded a disowned PowerShell retry loop that
  # outlived the refusal by half a minute.
  if [[ -z "${PRETAKEN_STDOUT}" ]]; then
    record PASS "refuse: taken socket announces nothing on stdout at all" "no EXPORT and no ACTION line — the refusal happens before any of them"
  else
    record FAIL "refuse: taken socket announces nothing on stdout at all" "stdout was: ${PRETAKEN_STDOUT}"
  fi
  if grep -q "background retry loop" <<<"${out}"; then
    record FAIL "refuse: taken socket schedules no window-restore loop" "the restore loop was scheduled before the refusal — it is disowned, so it outlives this launcher: ${out}"
  else
    record PASS "refuse: taken socket schedules no window-restore loop" "nothing was backgrounded before the refusal"
  fi

  # The LOCK file alone. KWin leaks both on the death path, and either one on
  # its own means something may still be serving that name.
  run_with_pretaken "taken-lock" ".lock"
  rc="${PRETAKEN_RC}"
  out="${PRETAKEN_OUT}"
  if [[ "${rc}" -ne 0 ]] && grep -q "already taken" <<<"${out}"; then
    record PASS "refuse: the per-run socket name is already taken (.lock alone)" "exit=${rc} — KWin leaks both files, so either one is enough"
  else
    record FAIL "refuse: the per-run socket name is already taken (.lock alone)" "exit=${rc} output=${out}"
  fi
  if grep -q "does not remove its own socket when it dies" <<<"${out}"; then
    record PASS "refuse: taken socket explains where a leftover comes from" "stderr names the crashed-run case rather than just refusing"
  else
    record FAIL "refuse: taken socket explains where a leftover comes from" "output=${out}"
  fi
}

test_free_socket_name_is_not_a_refusal() {
  # The positive control for the two checks above: with nothing pre-created the
  # same code path must run straight through. Without this, a step5 that
  # refused unconditionally would still look green.
  make_wsldesk_home "free-sock"
  run_launcher "free-sock" WAYLAND_DISPLAY=wayland-0
  if [[ "${LAST_EXIT}" -eq 0 ]] && grep -q '^ACTION spawn ' <<<"${LAST_STDOUT}"; then
    record PASS "a free socket name is not a refusal" "exit=0 and the spawn is announced"
  else
    record FAIL "a free socket name is not a refusal" "exit=${LAST_EXIT} stdout=${LAST_STDOUT} stderr=${LAST_STDERR}"
  fi
}

# ---------------------------------------------------------------------------
# 2. The normal run: the whole argv, the exports, and nothing else
# ---------------------------------------------------------------------------

test_normal_run() {
  make_wsldesk_home "normal"
  run_launcher "normal" WAYLAND_DISPLAY=wayland-0

  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "normal: exits 0" "exit=${LAST_EXIT}"
  else
    record FAIL "normal: exits 0" "exit=${LAST_EXIT} stderr=${LAST_STDERR}"
  fi

  local sock
  sock="$(announced_socket)"
  if [[ -n "${sock}" ]]; then
    record PASS "normal: the socket name is per-run (carries this run's pid)" "${sock}"
  else
    record FAIL "normal: the socket name is per-run (carries this run's pid)" "no wsl-kwin-<pid> name in stdout: ${LAST_STDOUT}"
    return
  fi

  # THE ARGV, byte for byte. Everything about this line is load-bearing: the
  # explicit host, our own -s (KWin's default is `wayland-0`), the size request
  # and --no-lockscreen — with NOTHING else, because every other flag KWin takes
  # selects a different backend or turns on an Xwayland this family does not
  # ship.
  local expected_argv="dbus-run-session -- ${DEFAULT_KWIN} --wayland-display wayland-0 -s ${sock} --width ${DRY_RUN_GEOMETRY%x*} --height ${DRY_RUN_GEOMETRY#*x} --no-lockscreen"
  local actual_argv
  actual_argv="$(spawn_argv)"
  if [[ "${actual_argv}" == "${expected_argv}" ]]; then
    record PASS "normal: EXACT argv" "${actual_argv}"
  else
    record FAIL "normal: EXACT argv" "expected '${expected_argv}', got '${actual_argv}'"
  fi

  # ...and the individual flags again, so a failure says WHICH part broke. The
  # first of these is the plan's mutation-law minimum.
  local line
  line="$(spawn_line)"
  if grep -qE " -s ${sock}( |$)" <<<"${line}"; then
    record PASS "normal: argv always carries our own -s <socket>" "-s ${sock}"
  else
    record FAIL "normal: argv always carries our own -s <socket>" "line=${line} — without it KWin serves its documented default 'wayland-0', which a live desktop session can already hold"
  fi
  if grep -qE ' --xwayland( |$)' <<<"${line}"; then
    record FAIL "normal: argv never carries --xwayland" "line=${line} — KWin's XwaylandLauncher builds a hardcoded argv with no -shm, which reproduces the glamor-death class on WSLg. v1 ships no X11 (see integration/launcher/xwayland-wsl for the patch-free route)"
  else
    record PASS "normal: argv never carries --xwayland" "absent"
  fi
  if grep -qE ' --(drm|virtual|wayland-fd)( |$)' <<<"${line}"; then
    record FAIL "normal: argv never carries --drm/--virtual/--wayland-fd" "line=${line} — each selects a different backend, and the nested-Wayland backend is the whole adapter"
  else
    record PASS "normal: argv never carries --drm/--virtual/--wayland-fd" "absent"
  fi
  if grep -qE " --wayland-display wayland-0( |$)" <<<"${line}"; then
    record PASS "normal: argv names the host display explicitly" "--wayland-display wayland-0"
  else
    record FAIL "normal: argv names the host display explicitly" "line=${line}"
  fi
  # --no-lockscreen, and its absence is a session-killer rather than a missing
  # nicety. Measured in Task 4 (task4-evidence/lock-battery.txt,
  # lock-repeat.txt): a standalone KWin registers a working screen locker whose
  # greeter cannot run without plasma-workspace, KWin reaches the locked state
  # ON ITS OWN, and 6 runs out of 6 with the locker enabled ended with the
  # compositor, the session and the launcher all killed by SIGUSR1 at exit 138.
  # A cascaded config key was measured NOT to prevent it, which is why this is a
  # flag here and not a line in integration/config/kwin/kwinrc.
  if grep -qE ' --no-lockscreen( |$)' <<<"${line}"; then
    record PASS "normal: argv always carries --no-lockscreen" "--no-lockscreen present"
  else
    record FAIL "normal: argv always carries --no-lockscreen" "line=${line} — without it the screen locker is live, its greeter cannot run in this scope, and its collapse takes the whole session down (measured 6/6, exit 138)"
  fi
  # ...and NOT its neighbour. --no-global-shortcuts exists, but nothing this
  # family can observe changes when it is passed (identical D-Bus object and
  # service-name lists; KWin still owns org.kde.kglobalaccel either way), and it
  # would be the flag that removes Alt+Tab. Same law as the config keys: a line
  # nobody has watched take effect does not ship.
  if grep -qE ' --no-global-shortcuts( |$)' <<<"${line}"; then
    record FAIL "normal: argv never carries --no-global-shortcuts" "line=${line} — measured to change nothing observable, and it is how Alt+Tab and the window-management keys are delivered"
  else
    record PASS "normal: argv never carries --no-global-shortcuts" "absent"
  fi
  if grep -qE " --width ${DRY_RUN_GEOMETRY%x*} --height ${DRY_RUN_GEOMETRY#*x}( |$)" <<<"${line}"; then
    record PASS "normal: the queried host mode becomes --width/--height, with the refresh rate dropped" "--width/--height from ${DRY_RUN_MODE}"
  else
    record FAIL "normal: the queried host mode becomes --width/--height, with the refresh rate dropped" "line=${line}"
  fi

  # THE PERMITTED EXPORT SET, and it is CONDITIONAL — which is why the count is
  # stated with its condition rather than as a bare number. This case runs with
  # no keymap installed in the scratch HOME, so the third export
  # (XKB_DEFAULT_OPTIONS) is correctly absent; the both-files-installed case in
  # section 4b asserts the 3-export shape. A bare "exactly 2" that happened to
  # pass because a fixture was missing would be a number nobody could act on.
  local export_count
  export_count="$(grep -c '^EXPORT ' <<<"${LAST_STDOUT}")"
  if [[ "${export_count}" -eq 2 ]]; then
    record PASS "normal: exactly 2 EXPORT lines when the keymap is NOT installed" "count=${export_count} (WAYLAND_DISPLAY and XDG_CONFIG_DIRS; XKB_DEFAULT_OPTIONS needs its two user-tree files)"
  else
    record FAIL "normal: exactly 2 EXPORT lines when the keymap is NOT installed" "count=${export_count}, stdout=${LAST_STDOUT}"
  fi
  if grep -qxF "EXPORT WAYLAND_DISPLAY=${sock}" <<<"${LAST_STDOUT}"; then
    record PASS "normal: EXPORT WAYLAND_DISPLAY=<KWin's own socket>" "the session sees ${sock}, not the host's wayland-0"
  else
    record FAIL "normal: EXPORT WAYLAND_DISPLAY=<KWin's own socket>" "stdout=${LAST_STDOUT}"
  fi
  if grep -qxF "EXPORT XDG_CONFIG_DIRS=${FIXTURE_WSLDESK_HOME}/kwin:${XDG_CONFIG_DIRS_DEFAULT}" <<<"${LAST_STDOUT}"; then
    record PASS "normal: EXPORT XDG_CONFIG_DIRS=<our dir>:<the XDG default>" "our directory first, /etc/xdg still there"
  else
    record FAIL "normal: EXPORT XDG_CONFIG_DIRS=<our dir>:<the XDG default>" "stdout=${LAST_STDOUT}"
  fi

  # THE FOUR EMPTY NAMESPACES. Checked as export-line prefixes so a variable
  # nobody has invented yet is caught too, then again over the WHOLE output so
  # one smuggled into the spawn line's environment is caught as well, then
  # named individually so a rename cannot quietly leave the prefix check
  # standing alone.
  local leaked_prefix
  leaked_prefix="$(grep -E '^EXPORT (KWIN_|AQ_|HYPRLAND_|WLR_)' <<<"${LAST_STDOUT}" || true)"
  if [[ -z "${leaked_prefix}" ]]; then
    record PASS "normal: no EXPORT KWIN_*/AQ_*/HYPRLAND_*/WLR_*" "no line matches ^EXPORT (KWIN_|AQ_|HYPRLAND_|WLR_)"
  else
    record FAIL "normal: no EXPORT KWIN_*/AQ_*/HYPRLAND_*/WLR_*" "found: ${leaked_prefix}"
  fi
  # (^| ) rather than a bare prefix, so this does not match the launcher's own
  # WSLDESK_KWIN_SESSION / WSLDESK_KWIN_GEOMETRY names.
  local leaked_anywhere
  leaked_anywhere="$(grep -oE '(^| )(KWIN_|AQ_|HYPRLAND_|WLR_)[A-Z0-9_]*=' <<<"${LAST_STDOUT}" || true)"
  if [[ -z "${leaked_anywhere}" ]]; then
    record PASS "normal: none of the four namespaces appears anywhere in the contract output" "not in EXPORT lines, not in the spawn line's environment"
  else
    record FAIL "normal: none of the four namespaces appears anywhere in the contract output" "found: ${leaked_anywhere}"
  fi
  local other_vars=(KWIN_WAYLAND_RENDER_DEVICE KWIN_COMPOSE KWIN_OPENGL_INTERFACE AQ_NO_KMS_REQUIREMENT AQ_DRM_DEVICES HYPRLAND_FORCE_SOFTWARE HYPRLAND_INSTANCE_SIGNATURE WLR_BACKENDS WLR_RENDERER MESA_LOADER_DRIVER_OVERRIDE GALLIUM_DRIVER LIBGL_ALWAYS_SOFTWARE LD_LIBRARY_PATH)
  local leaked="" v
  for v in "${other_vars[@]}"; do
    grep -q "^EXPORT ${v}=" <<<"${LAST_STDOUT}" && leaked="${leaked}${v} "
  done
  if [[ -z "${leaked}" ]]; then
    record PASS "normal: none of the named compositor/GPU vars is exported" "none of: ${other_vars[*]}"
  else
    record FAIL "normal: none of the named compositor/GPU vars is exported" "found: ${leaked}"
  fi

  # QT_FORCE_STDERR_LOGGING is REQUIRED (without it every Qt diagnostic,
  # including KWin's cause of death, goes to the journal and the user's
  # terminal shows nothing) — and scoped to the compositor rather than exported
  # into the user's session, so it is announced in the spawn line and must NOT
  # be an EXPORT line.
  # ANNOUNCEMENT-ONLY (see the header): the export itself can be deleted with
  # this check still green. Nothing automated covers the real export yet.
  if grep -q 'QT_FORCE_STDERR_LOGGING=1 in its environment' <<<"${line}"; then
    record PASS "normal: QT_FORCE_STDERR_LOGGING=1 is in the compositor's environment" "announced on the spawn line"
  else
    record FAIL "normal: QT_FORCE_STDERR_LOGGING=1 is in the compositor's environment" "line=${line} — without it KWin's diagnostics go to the systemd journal and a startup failure prints nothing where the user is looking"
  fi
  if grep -q '^EXPORT QT_FORCE_STDERR_LOGGING' <<<"${LAST_STDOUT}"; then
    record FAIL "normal: QT_FORCE_STDERR_LOGGING is NOT exported into the session" "it appeared as an EXPORT line — where the user's own Qt apps log is not this launcher's decision"
  else
    record PASS "normal: QT_FORCE_STDERR_LOGGING is NOT exported into the session" "scoped to the compositor's own subshell"
  fi

  # No sudo on this path at all — this launcher needs no privilege of any kind.
  if grep -qF 'sudo' <<<"${LAST_STDOUT}"; then
    record FAIL "normal: no sudo ACTION lines" "found: $(grep -F sudo <<<"${LAST_STDOUT}")"
  else
    record PASS "normal: no sudo ACTION lines" "no ACTION mentions sudo"
  fi
  # The build prefix must never appear: this family compiles nothing and runs
  # the distro's own stock binary.
  if grep -qF 'build/prefix' <<<"${LAST_STDOUT}${LAST_STDERR}"; then
    record FAIL "normal: no build/prefix path leaks into the launcher's output" "found: $(grep -F 'build/prefix' <<<"${LAST_STDOUT}${LAST_STDERR}")"
  else
    record PASS "normal: no build/prefix path leaks into the launcher's output" "absent from stdout and stderr"
  fi

  # The window-restore handoff, with THIS family's title pattern. Getting it
  # wrong is invisible until a real Windows box fails to find the window, and
  # the other two families' patterns do not match KWin's toplevel.
  if grep -qF "find '${WINDOW_TITLE_PATTERN}'" <<<"${LAST_STDOUT}"; then
    record PASS "normal: the window-restore handoff uses KWin's own title pattern" "${WINDOW_TITLE_PATTERN}"
  else
    record FAIL "normal: the window-restore handoff uses KWin's own title pattern" "stdout=${LAST_STDOUT}"
  fi
  if grep -qE "aquamarine - WAYLAND|wlroots - WL" <<<"${LAST_STDOUT}"; then
    record FAIL "normal: not another family's window title pattern" "found a Hyprland/sway title pattern: ${LAST_STDOUT}"
  else
    record PASS "normal: not another family's window title pattern" "no aquamarine/wlroots title pattern"
  fi

  # The geometry caveat has to be SAID. --width/--height were measured to have
  # no observable effect on the nested output, so a reader of this launcher's
  # output must not come away thinking the size is a guarantee.
  if grep -q "are a request" <<<"${LAST_STDERR}"; then
    record PASS "normal: the launcher says --width/--height are a request, not a guarantee" "stderr carries the caveat"
  else
    record FAIL "normal: the launcher says --width/--height are a request, not a guarantee" "stderr=${LAST_STDERR}"
  fi

  assert_no_side_effects "normal"
}

# ---------------------------------------------------------------------------
# 3. The XDG_CONFIG_DIRS prepend
# ---------------------------------------------------------------------------

test_config_dirs_prepends_not_replaces() {
  make_wsldesk_home "cfg-prepend"
  run_launcher "cfg-prepend" WAYLAND_DISPLAY=wayland-0 XDG_CONFIG_DIRS=/etc/xdg:/usr/local/etc/xdg

  if grep -qxF "EXPORT XDG_CONFIG_DIRS=${FIXTURE_WSLDESK_HOME}/kwin:/etc/xdg:/usr/local/etc/xdg" <<<"${LAST_STDOUT}"; then
    record PASS "XDG_CONFIG_DIRS: prepended, with the existing value kept whole" "our dir first, both existing entries after it"
  else
    record FAIL "XDG_CONFIG_DIRS: prepended, with the existing value kept whole" "stdout=${LAST_STDOUT}"
  fi
  # The failure that matters is REPLACEMENT — an export naming only our own
  # directory silently drops every other config source for the whole session.
  if grep -qxF "EXPORT XDG_CONFIG_DIRS=${FIXTURE_WSLDESK_HOME}/kwin" <<<"${LAST_STDOUT}"; then
    record FAIL "XDG_CONFIG_DIRS: never replaces the existing value" "the export names only our directory: every other config source is gone for everything started in this session"
  else
    record PASS "XDG_CONFIG_DIRS: never replaces the existing value" "the existing entries survive the prepend"
  fi
}

test_config_dirs_default_when_unset() {
  make_wsldesk_home "cfg-unset"
  run_launcher "cfg-unset" WAYLAND_DISPLAY=wayland-0

  # With XDG_CONFIG_DIRS unset the basedir spec's default is /etc/xdg. Writing
  # just our own directory would be a system-wide behaviour change; writing
  # "<dir>:" would leave an empty entry.
  if grep -qxF "EXPORT XDG_CONFIG_DIRS=${FIXTURE_WSLDESK_HOME}/kwin:${XDG_CONFIG_DIRS_DEFAULT}" <<<"${LAST_STDOUT}"; then
    record PASS "XDG_CONFIG_DIRS: unset becomes <our dir>:${XDG_CONFIG_DIRS_DEFAULT}, the spec default" "the default is spelled out rather than dropped"
  else
    record FAIL "XDG_CONFIG_DIRS: unset becomes <our dir>:${XDG_CONFIG_DIRS_DEFAULT}, the spec default" "stdout=${LAST_STDOUT}"
  fi
  if grep -qE '^EXPORT XDG_CONFIG_DIRS=.*:$' <<<"${LAST_STDOUT}"; then
    record FAIL "XDG_CONFIG_DIRS: no trailing empty entry" "the exported value ends in a colon: ${LAST_STDOUT}"
  else
    record PASS "XDG_CONFIG_DIRS: no trailing empty entry" "no trailing colon"
  fi
}

# ---------------------------------------------------------------------------
# 4b. THE KEYMAP OPTION EXPORT, both branches
# ---------------------------------------------------------------------------
#
# XKB_DEFAULT_OPTIONS is the one piece of the keymap that cannot be a config
# key: KWin ignores keyboard options in kxkbrc entirely (measured with a stock
# option that needs no file of ours, under both `Options=` and `X11Options=`),
# and honours the environment instead. Its failure mode is quiet — an
# unresolvable option makes libxkbcommon print one line and carry on with the
# keymap, so F13/F14 just do not work — which is why BOTH branches are asserted
# here rather than only the happy one.
test_xkb_option_exported_when_both_files_installed() {
  make_wsldesk_home "xkb-both"
  make_xkb_home "xkb-both" both
  run_launcher "xkb-both" WAYLAND_DISPLAY=wayland-0

  if grep -qxF "EXPORT XKB_DEFAULT_OPTIONS=wsl:fkeys" <<<"${LAST_STDOUT}"; then
    record PASS "keymap: XKB_DEFAULT_OPTIONS=wsl:fkeys exported when both user-tree files are readable" "exact EXPORT line matched"
  else
    record FAIL "keymap: XKB_DEFAULT_OPTIONS=wsl:fkeys exported when both user-tree files are readable" "stdout=${LAST_STDOUT}"
  fi
  if grep -q 'Alt+Tab' <<<"${LAST_STDERR}"; then
    record PASS "keymap: the launcher says what the export is FOR" "stderr names the Alt+Tab/Alt+F4 routing the option delivers"
  else
    record FAIL "keymap: the launcher says what the export is FOR" "stderr=${LAST_STDERR}"
  fi
  # The OTHER half of the permitted-set assertion: with the keymap installed the
  # set grows to exactly three, and to no more than three.
  local n
  n="$(grep -c '^EXPORT ' <<<"${LAST_STDOUT}")"
  if [[ "${n}" -eq 3 ]]; then
    record PASS "keymap: the permitted export set grows to exactly 3 when the keymap IS installed" "count=${n} — WAYLAND_DISPLAY, XDG_CONFIG_DIRS, XKB_DEFAULT_OPTIONS, and nothing else"
  else
    record FAIL "keymap: the permitted export set grows to exactly 3 when the keymap IS installed" "count=${n}, stdout=${LAST_STDOUT}"
  fi
  if grep -qE '^EXPORT (KWIN_|AQ_|HYPRLAND_|WLR_)' <<<"${LAST_STDOUT}"; then
    record FAIL "keymap: the keymap branch leaks none of the four forbidden namespaces" "found: $(grep -E '^EXPORT (KWIN_|AQ_|HYPRLAND_|WLR_)' <<<"${LAST_STDOUT}")"
  else
    record PASS "keymap: the keymap branch leaks none of the four forbidden namespaces" "the added export is libxkbcommon's own name, not a compositor selector"
  fi
}

test_xkb_option_absent_when_nothing_installed() {
  make_wsldesk_home "xkb-none"
  make_xkb_home "xkb-none" none
  run_launcher "xkb-none" WAYLAND_DISPLAY=wayland-0

  if grep -q '^EXPORT XKB_DEFAULT_OPTIONS' <<<"${LAST_STDOUT}"; then
    record FAIL "keymap: no export when neither user-tree file is installed" "an option nothing can resolve was exported anyway: ${LAST_STDOUT}"
  else
    record PASS "keymap: no export when neither user-tree file is installed" "no EXPORT XKB_DEFAULT_OPTIONS line"
  fi
  if grep -q 'not exporting XKB_DEFAULT_OPTIONS' <<<"${LAST_STDERR}"; then
    record PASS "keymap: the launcher SAYS SO instead of exporting silently" "stderr explains what is missing"
  else
    record FAIL "keymap: the launcher SAYS SO instead of exporting silently" "stderr=${LAST_STDERR}"
  fi
  if grep -q 'symbols/wsl' <<<"${LAST_STDERR}" && grep -q 'rules/evdev' <<<"${LAST_STDERR}"; then
    record PASS "keymap: the message NAMES both missing files" "a user can act on it without reading the source"
  else
    record FAIL "keymap: the message NAMES both missing files" "stderr=${LAST_STDERR}"
  fi
  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "keymap: a missing keymap is not an error" "exit=0 — the Super key half and the session both still work"
  else
    record FAIL "keymap: a missing keymap is not an error" "exit=${LAST_EXIT}"
  fi
}

test_xkb_option_absent_when_only_half_installed() {
  # The rules file is the half most likely to be missing: it lands on a path a
  # user may already own, so the install tells them to MERGE rather than copy,
  # and a merge that never happened looks exactly like this.
  make_wsldesk_home "xkb-half"
  make_xkb_home "xkb-half" symbols-only
  run_launcher "xkb-half" WAYLAND_DISPLAY=wayland-0
  if grep -q '^EXPORT XKB_DEFAULT_OPTIONS' <<<"${LAST_STDOUT}"; then
    record FAIL "keymap: no export when only the symbols component is installed" "the option would not resolve: ${LAST_STDOUT}"
  else
    record PASS "keymap: no export when only the symbols component is installed" "no EXPORT line; the rules file is what maps the option name"
  fi
  if grep -q 'rules/evdev' <<<"${LAST_STDERR}" && ! grep -q 'symbols/wsl' <<<"${LAST_STDERR}"; then
    record PASS "keymap: the message names ONLY the file that is actually missing" "rules/evdev named, symbols/wsl not — a message that lists both would send the user to fix a file that is fine"
  else
    record FAIL "keymap: the message names ONLY the file that is actually missing" "stderr=${LAST_STDERR}"
  fi
}

test_xkb_option_appends_and_never_replaces() {
  # Same law as the XDG_CONFIG_DIRS prepend: a user who set their own XKB
  # options must not lose them because we wanted one more.
  make_wsldesk_home "xkb-append"
  make_xkb_home "xkb-append" both
  run_launcher "xkb-append" WAYLAND_DISPLAY=wayland-0 XKB_DEFAULT_OPTIONS=caps:swapescape

  if grep -qxF "EXPORT XKB_DEFAULT_OPTIONS=caps:swapescape,wsl:fkeys" <<<"${LAST_STDOUT}"; then
    record PASS "keymap: an existing XKB_DEFAULT_OPTIONS is kept and ours is APPENDED" "caps:swapescape,wsl:fkeys — their value first, ours after it"
  else
    record FAIL "keymap: an existing XKB_DEFAULT_OPTIONS is kept and ours is APPENDED" "stdout=${LAST_STDOUT}"
  fi
  if grep -qxF "EXPORT XKB_DEFAULT_OPTIONS=wsl:fkeys" <<<"${LAST_STDOUT}"; then
    record FAIL "keymap: never REPLACES an existing XKB_DEFAULT_OPTIONS" "the user's own option was dropped: ${LAST_STDOUT}"
  else
    record PASS "keymap: never REPLACES an existing XKB_DEFAULT_OPTIONS" "the exported value is not ours alone"
  fi
}

test_xkb_option_not_duplicated() {
  make_wsldesk_home "xkb-dup"
  make_xkb_home "xkb-dup" both
  run_launcher "xkb-dup" WAYLAND_DISPLAY=wayland-0 XKB_DEFAULT_OPTIONS=wsl:fkeys

  if grep -q '^EXPORT XKB_DEFAULT_OPTIONS' <<<"${LAST_STDOUT}"; then
    record FAIL "keymap: an already-present option is left exactly as it is" "re-exported instead of left alone: ${LAST_STDOUT}"
  else
    record PASS "keymap: an already-present option is left exactly as it is" "no EXPORT line — the value already carried wsl:fkeys"
  fi
  if grep -q 'already contains' <<<"${LAST_STDERR}"; then
    record PASS "keymap: and it says why it did nothing" "stderr explains rather than staying silent"
  else
    record FAIL "keymap: and it says why it did nothing" "stderr=${LAST_STDERR}"
  fi
}

test_xkb_option_absent_when_rules_file_has_no_mapping() {
  # THE MERGE-NEVER-HAPPENED CASE, and the likeliest real failure: the rules
  # file is the one path this project ships that a user may already own, so the
  # install says MERGE rather than copy. Readability cannot see a missing
  # merge; only the content can.
  make_wsldesk_home "xkb-unmapped"
  make_xkb_home "xkb-unmapped" rules-unmapped
  run_launcher "xkb-unmapped" WAYLAND_DISPLAY=wayland-0

  if grep -q '^EXPORT XKB_DEFAULT_OPTIONS' <<<"${LAST_STDOUT}"; then
    record FAIL "keymap: no export when the rules file exists but maps nothing" "libxkbcommon would answer 'Unrecognized RMLVO option' once and carry on, and the keys would be quietly dead: ${LAST_STDOUT}"
  else
    record PASS "keymap: no export when the rules file exists but maps nothing" "readable is not enough — the mapping has to be in it"
  fi
  if grep -q 'does not map that option' <<<"${LAST_STDERR}"; then
    record PASS "keymap: the half-finished merge is named as such" "stderr tells the user to add the mapping lines to their own file"
  else
    record FAIL "keymap: the half-finished merge is named as such" "stderr=${LAST_STDERR}"
  fi
  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "keymap: a half-finished merge is not an error" "exit=0 — the Super key half is unaffected"
  else
    record FAIL "keymap: a half-finished merge is not an error" "exit=${LAST_EXIT}"
  fi
}

test_warns_when_kxkbrc_missing_from_an_installed_pack() {
  # kwinrc GATES the prepend; kxkbrc carries the only setting the pack has. One
  # without the other is a half-install whose whole symptom is a dead Super key
  # and, before this branch existed, no message at all.
  make_wsldesk_home "kx-missing" "kwinrc-only"
  run_launcher "kx-missing" WAYLAND_DISPLAY=wayland-0

  if grep -q 'kxkbrc is not installed' <<<"${LAST_STDERR}"; then
    record PASS "config: a pack with kwinrc but no kxkbrc is reported" "stderr says the Super key will not work rather than leaving it to be discovered"
  else
    record FAIL "config: a pack with kwinrc but no kxkbrc is reported" "stderr=${LAST_STDERR}"
  fi
  if grep -q '^EXPORT XDG_CONFIG_DIRS' <<<"${LAST_STDOUT}"; then
    record PASS "config: the directory is still prepended — kwinrc is what gates that" "a missing kxkbrc does not switch the cascade off"
  else
    record FAIL "config: the directory is still prepended — kwinrc is what gates that" "stdout=${LAST_STDOUT}"
  fi
  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "config: a missing kxkbrc is not an error" "exit=0"
  else
    record FAIL "config: a missing kxkbrc is not an error" "exit=${LAST_EXIT}"
  fi
}

test_config_dirs_absent_when_kwinrc_not_installed() {

  make_wsldesk_home "cfg-none" "no-kwinrc"
  run_launcher "cfg-none" WAYLAND_DISPLAY=wayland-0

  if grep -q '^EXPORT XDG_CONFIG_DIRS' <<<"${LAST_STDOUT}"; then
    record FAIL "XDG_CONFIG_DIRS: not prepended when there is no kwinrc to cascade" "a directory with no kwinrc in it changes nothing except every application's config search path: ${LAST_STDOUT}"
  else
    record PASS "XDG_CONFIG_DIRS: not prepended when there is no kwinrc to cascade" "no EXPORT XDG_CONFIG_DIRS line"
  fi
  if grep -q "is not installed" <<<"${LAST_STDERR}"; then
    record PASS "XDG_CONFIG_DIRS: says the config file is missing, and that the session still starts" "stderr names the missing file"
  else
    record FAIL "XDG_CONFIG_DIRS: says the config file is missing, and that the session still starts" "stderr=${LAST_STDERR}"
  fi
  if [[ "${LAST_EXIT}" -eq 0 ]]; then
    record PASS "XDG_CONFIG_DIRS: a missing config file is not an error" "exit=0 — KWin's stock defaults are a working session"
  else
    record FAIL "XDG_CONFIG_DIRS: a missing config file is not an error" "exit=${LAST_EXIT}"
  fi
}

test_never_touches_the_users_own_kwinrc() {
  make_wsldesk_home "userrc"
  local home="${SCRATCH_BASE}/userrc-home"
  mkdir -p -- "${home}/.config"
  printf '[Windows]\nPlacement=Smart\n' >"${home}/.config/kwinrc"
  local before
  before="$(stat -c '%i:%Y:%s' -- "${home}/.config/kwinrc")"

  run_launcher "userrc" WAYLAND_DISPLAY=wayland-0

  local after
  after="$(stat -c '%i:%Y:%s' -- "${home}/.config/kwinrc")"
  if [[ "${before}" == "${after}" ]]; then
    record PASS "the user's own kwinrc is not read, written or replaced" "inode/mtime/size identical before and after (${after})"
  else
    record FAIL "the user's own kwinrc is not read, written or replaced" "before ${before}, after ${after}"
  fi
  if grep -qF "${home}/.config/kwinrc" <<<"${LAST_STDOUT}"; then
    record FAIL "the user's own kwinrc is never named in an ACTION" "an ACTION line names it: ${LAST_STDOUT}"
  else
    record PASS "the user's own kwinrc is never named in an ACTION" "the contract output never mentions it — the cascade is the only mechanism"
  fi
}

# ---------------------------------------------------------------------------
# 4. Geometry
# ---------------------------------------------------------------------------

test_geometry_override() {
  make_wsldesk_home "geom"
  run_launcher "geom" WAYLAND_DISPLAY=wayland-0 WSLDESK_KWIN_GEOMETRY=1600x900

  if grep -qE ' --width 1600 --height 900( |$)' <<<"$(spawn_line)"; then
    record PASS "WSLDESK_KWIN_GEOMETRY: used verbatim, split across --width/--height" "1600x900"
  else
    record FAIL "WSLDESK_KWIN_GEOMETRY: used verbatim, split across --width/--height" "stdout=${LAST_STDOUT}"
  fi
  # An override means there is nothing to ask Windows, and skipping the query
  # removes a whole failure mode (no powershell.exe) from a run that does not
  # need it.
  if grep -q 'query the Windows primary display' <<<"${LAST_STDOUT}"; then
    record FAIL "WSLDESK_KWIN_GEOMETRY: the Windows display-mode query is skipped entirely" "the query was still announced: ${LAST_STDOUT}"
  else
    record PASS "WSLDESK_KWIN_GEOMETRY: the Windows display-mode query is skipped entirely" "no query ACTION line"
  fi
  if grep -qF "${DRY_RUN_GEOMETRY}" <<<"${LAST_STDOUT}"; then
    record FAIL "WSLDESK_KWIN_GEOMETRY: the queried default is not also present" "found ${DRY_RUN_GEOMETRY} in: ${LAST_STDOUT}"
  else
    record PASS "WSLDESK_KWIN_GEOMETRY: the queried default is not also present" "no ${DRY_RUN_GEOMETRY} anywhere in stdout"
  fi
}

test_geometry_from_wsldesk_mode() {
  make_wsldesk_home "mode"
  run_launcher "mode" WAYLAND_DISPLAY=wayland-0 WSLDESK_MODE=1366x768@50

  if grep -qE ' --width 1366 --height 768( |$)' <<<"$(spawn_line)"; then
    record PASS "WSLDESK_MODE: WxH@Hz becomes --width/--height with the rate dropped" "1366x768 from 1366x768@50"
  else
    record FAIL "WSLDESK_MODE: WxH@Hz becomes --width/--height with the rate dropped" "stdout=${LAST_STDOUT}"
  fi
  if grep -qE '(--width|--height|-s) [0-9]*@' <<<"${LAST_STDOUT}"; then
    record FAIL "WSLDESK_MODE: no refresh rate reaches the argv" "an @rate survived into the argv: ${LAST_STDOUT}"
  else
    record PASS "WSLDESK_MODE: no refresh rate reaches the argv" "KWin's sizing flags take pixels only"
  fi
}

# ---------------------------------------------------------------------------
# 5. The session hand-off
# ---------------------------------------------------------------------------

test_session_from_env() {
  make_wsldesk_home "session-env"
  run_launcher "session-env" WAYLAND_DISPLAY=wayland-0 WSLDESK_KWIN_SESSION='foot -e tmux'

  # A command STRING needs a shell to parse it; that is the only reason bash -c
  # appears here, and the argv form below deliberately does NOT get one.
  if grep -qxF "ACTION run the session command as a supervised child: bash -c foot -e tmux" <<<"${LAST_STDOUT}"; then
    record PASS "WSLDESK_KWIN_SESSION: run through bash -c, supervised" "exact ACTION line matched"
  else
    record FAIL "WSLDESK_KWIN_SESSION: run through bash -c, supervised" "stdout=${LAST_STDOUT}"
  fi
  if grep -q "TERM the identity-checked kwin_wayland" <<<"${LAST_STDOUT}"; then
    record PASS "WSLDESK_KWIN_SESSION: teardown on session exit is announced, and identity-checked" "ACTION names the identity-checked TERM"
  else
    record FAIL "WSLDESK_KWIN_SESSION: teardown on session exit is announced, and identity-checked" "stdout=${LAST_STDOUT}"
  fi
  # THE dbus teardown ordering law: TERM to the dbus-run-session wrapper
  # orphans BOTH the daemon and the compositor to PID 1, still running
  # (measured). The announcement has to say which one gets the signal, because
  # that is the only place a reader can check it without a rig.
  # ANNOUNCEMENT-ONLY (see the header): this proves the contract says
  # TERM-the-child, not that terminate_kwin signals the child. Deleting the
  # real behaviour leaves this green.
  if grep -q "never the dbus-run-session wrapper" <<<"${LAST_STDOUT}"; then
    record PASS "WSLDESK_KWIN_SESSION: the teardown announces TERM-the-child, never the wrapper" "a TERM to the wrapper orphans the daemon AND the compositor to PID 1"
  else
    record FAIL "WSLDESK_KWIN_SESSION: the teardown announces TERM-the-child, never the wrapper" "stdout=${LAST_STDOUT}"
  fi
}

test_session_from_argv() {
  make_wsldesk_home "session-argv"
  run_launcher "session-argv" WAYLAND_DISPLAY=wayland-0 -- foot -e tmux

  if grep -qxF "ACTION run the session command as a supervised child: foot -e tmux" <<<"${LAST_STDOUT}"; then
    record PASS "argv session: run directly, with no shell in between" "exact ACTION line matched"
  else
    record FAIL "argv session: run directly, with no shell in between" "stdout=${LAST_STDOUT}"
  fi
  if grep -q "^ACTION run the session command as a supervised child: bash -c" <<<"${LAST_STDOUT}"; then
    record FAIL "argv session: no shell is interposed" "an argv session was wrapped in bash -c: ${LAST_STDOUT}"
  else
    record PASS "argv session: no shell is interposed" "no bash -c on this path"
  fi
}

test_no_session() {
  make_wsldesk_home "no-session"
  run_launcher "no-session" WAYLAND_DISPLAY=wayland-0

  if grep -qxF "ACTION no session command: leave the compositor up and print how to reach it" <<<"${LAST_STDOUT}"; then
    record PASS "no session: the bare compositor is announced, not an exec" "exact ACTION line matched"
  else
    record FAIL "no session: the bare compositor is announced, not an exec" "stdout=${LAST_STDOUT}"
  fi
  if grep -q "^ACTION exec" <<<"${LAST_STDOUT}"; then
    record FAIL "no session: nothing is exec'd on any path" "found an exec ACTION: ${LAST_STDOUT} — an exec'd compositor cannot be followed by an identity-checked TERM"
  else
    record PASS "no session: nothing is exec'd on any path" "the compositor is supervised, never exec'd"
  fi
}

test_session_is_never_handed_to_kwin() {
  # The measured decision, asserted as argv. `--exit-with-session` genuinely
  # works — it splits its value shell-style and propagates the session's exit
  # status — but given a value its splitter cannot turn into a program (an
  # ordinary `FOO=bar cmd` prefix) it starts NOTHING and says NOTHING, and KWin
  # then runs on with an empty compositor. The positional `applications`
  # argument is worse: `kwin_wayland ... foot -e tmux` dies at parse with
  # "Unknown option 'e'". Both measured in task3-evidence/.
  make_wsldesk_home "handoff"
  run_launcher "handoff" WAYLAND_DISPLAY=wayland-0 WSLDESK_KWIN_SESSION='foot -e tmux'

  local line
  line="$(spawn_line)"
  if grep -qE ' --exit-with-session( |$)' <<<"${line}"; then
    record FAIL "the session is never handed to KWin's --exit-with-session" "line=${line} — a value its splitter cannot turn into a program (FOO=bar cmd) starts nothing, silently, and KWin runs on with an empty compositor"
  else
    record PASS "the session is never handed to KWin's --exit-with-session" "absent from the argv"
  fi
  # The session command must not appear in the compositor's argv AT ALL —
  # that is what a positional `applications` hand-off would look like.
  if grep -qE ' (foot|tmux)( |$)' <<<"${line}"; then
    record FAIL "the session is never a positional argument to kwin_wayland" "line=${line} — QCommandLineParser claims the session's own flags: 'kwin_wayland ... foot -e tmux' dies with \"Unknown option 'e'\""
  else
    record PASS "the session is never a positional argument to kwin_wayland" "the compositor's argv ends after --height"
  fi
}

# ---------------------------------------------------------------------------
# 6. The D-Bus branch
# ---------------------------------------------------------------------------

test_dbus_reuses_an_existing_bus() {
  make_wsldesk_home "dbus-reuse"
  run_launcher "dbus-reuse" WAYLAND_DISPLAY=wayland-0 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus

  local line
  line="$(spawn_line)"
  if grep -q 'dbus-run-session' <<<"${line}"; then
    record FAIL "D-Bus: an existing DBUS_SESSION_BUS_ADDRESS is reused, not nested" "line=${line} — a second bus inside a session that already has one"
  else
    record PASS "D-Bus: an existing DBUS_SESSION_BUS_ADDRESS is reused, not nested" "no dbus-run-session in the spawn line"
  fi
  if grep -q 'on the session bus already at DBUS_SESSION_BUS_ADDRESS' <<<"${line}"; then
    record PASS "D-Bus: the reuse branch says which bus it is using" "the spawn line names the inherited address"
  else
    record FAIL "D-Bus: the reuse branch says which bus it is using" "line=${line}"
  fi
  # There is no private bus to read an address back from on this path, so the
  # hand-back must not be announced either.
  if grep -q 'read its address back from' <<<"${LAST_STDOUT}"; then
    record FAIL "D-Bus: no address hand-back is announced when an existing bus is reused" "there is no private bus to read back: ${LAST_STDOUT}"
  else
    record PASS "D-Bus: no address hand-back is announced when an existing bus is reused" "the session already has the address it inherited"
  fi

  # The argv itself must be identical either way: the bus decision is about the
  # wrapper, never about what the compositor is asked for.
  local sock
  sock="$(announced_socket)"
  if [[ "$(spawn_argv)" == "${DEFAULT_KWIN} --wayland-display wayland-0 -s ${sock} --width ${DRY_RUN_GEOMETRY%x*} --height ${DRY_RUN_GEOMETRY#*x} --no-lockscreen" ]]; then
    record PASS "D-Bus: reusing a bus does not change the compositor's argv" "$(spawn_argv)"
  else
    record FAIL "D-Bus: reusing a bus does not change the compositor's argv" "got '$(spawn_argv)'"
  fi
}

test_dbus_starts_a_private_bus_when_there_is_none() {
  make_wsldesk_home "dbus-private"
  run_launcher "dbus-private" WAYLAND_DISPLAY=wayland-0

  local line
  line="$(spawn_line)"
  if grep -qE '^ACTION spawn dbus-run-session -- ' <<<"${line}"; then
    record PASS "D-Bus: a private bus is started when the environment has none" "dbus-run-session -- leads the argv"
  else
    record FAIL "D-Bus: a private bus is started when the environment has none" "line=${line}"
  fi
  if grep -q 'dies with the run' <<<"${line}"; then
    record PASS "D-Bus: the private bus is announced as non-resident" "the spawn line says it dies with the run"
  else
    record FAIL "D-Bus: the private bus is announced as non-resident" "line=${line}"
  fi
  # The session has to end up on the SAME bus as the compositor. On this path
  # the address only exists inside dbus-run-session's child, and KWin's
  # /proc/<pid>/environ is root-owned, so it is written to a file and read
  # back. Measured consequence of not doing it: the compositor on the private
  # bus and the session on none at all — and this is the common case on WSL,
  # where a plain shell has no DBUS_SESSION_BUS_ADDRESS to inherit.
  local sock
  sock="$(announced_socket)"
  # ANNOUNCEMENT-ONLY (see the header) — but this one IS covered for real, by
  # the live probe's private arm, which reads the SESSION's own
  # DBUS_SESSION_BUS_ADDRESS rather than the launcher's promise about it.
  if grep -qxF "ACTION once that private bus is up: read its address back from ${LAST_RUNTIME}/${sock}.dbusaddr and export DBUS_SESSION_BUS_ADDRESS for the session, so the session and the compositor share ONE bus" <<<"${LAST_STDOUT}"; then
    record PASS "D-Bus: the private bus' address is handed back to the session" "exact ACTION line matched, naming the per-run file beside our socket"
  else
    record FAIL "D-Bus: the private bus' address is handed back to the session" "stdout=${LAST_STDOUT}"
  fi
  # It is an ACTION and not an EXPORT because the value cannot exist before the
  # bus does — a dry run that printed EXPORT DBUS_SESSION_BUS_ADDRESS=<something>
  # would be inventing an address.
  if grep -q '^EXPORT DBUS_SESSION_BUS_ADDRESS' <<<"${LAST_STDOUT}"; then
    record FAIL "D-Bus: a dry run does not invent a bus address" "an EXPORT line carries an address no bus has produced: ${LAST_STDOUT}"
  else
    record PASS "D-Bus: a dry run does not invent a bus address" "the hand-back is announced as an ACTION, with no fabricated value"
  fi

  # dbus-launch must never appear anywhere: its own man page says the daemon it
  # starts is not terminated on logout, which is the resident-daemon leak this
  # project refuses.
  if grep -qF 'dbus-launch' <<<"${LAST_STDOUT}${LAST_STDERR}"; then
    record FAIL "D-Bus: dbus-launch is never used" "found dbus-launch in the output — it leaves a daemon nothing reaps"
  else
    record PASS "D-Bus: dbus-launch is never used" "absent from stdout and stderr"
  fi
}

# ---------------------------------------------------------------------------
# 7. The test hook, and the install shape
# ---------------------------------------------------------------------------

test_kwin_test_hook() {
  make_wsldesk_home "hook"
  local stub="${SCRATCH_BASE}/stub-kwin"
  : >"${stub}"
  chmod +x -- "${stub}"
  run_launcher "hook" WAYLAND_DISPLAY=wayland-0 WSLDESK_TEST_KWIN="${stub}"

  if grep -qE "^ACTION spawn dbus-run-session -- ${stub} --wayland-display wayland-0 -s wsl-kwin-[0-9]+ " <<<"${LAST_STDOUT}"; then
    record PASS "WSLDESK_TEST_KWIN: the announced binary is the hook's" "${stub}"
  else
    record FAIL "WSLDESK_TEST_KWIN: the announced binary is the hook's" "stdout=${LAST_STDOUT}"
  fi
  # The identity check names the comm of what would ACTUALLY be launched, not
  # the comm of the default binary — a dry run that announced a check it would
  # not make is announcing fiction.
  if grep -qF "comm stub-kwin " <<<"${LAST_STDOUT}"; then
    record PASS "WSLDESK_TEST_KWIN: the announced identity check names the hook's comm" "comm stub-kwin"
  else
    record FAIL "WSLDESK_TEST_KWIN: the announced identity check names the hook's comm" "stdout=${LAST_STDOUT}"
  fi
}

test_announced_comm_is_truncated_like_the_kernel_does() {
  # /proc/<pid>/comm is capped at 15 characters by the kernel, so an identity
  # check that compared the full basename would never match for a
  # longer-named binary. `kwin_wayland` is 12 and never hits this — which is
  # exactly why it needs its own check rather than being left to chance.
  # (Found the honest way: the first version of the hook test above used a
  # 17-character stub name and failed against the launcher's correct output.)
  make_wsldesk_home "comm-trunc"
  local stub="${SCRATCH_BASE}/stub-kwin-with-a-very-long-name"
  : >"${stub}"
  chmod +x -- "${stub}"
  run_launcher "comm-trunc" WAYLAND_DISPLAY=wayland-0 WSLDESK_TEST_KWIN="${stub}"

  local base expected
  base="$(basename -- "${stub}")"
  expected="${base:0:15}"
  if grep -qF "comm ${expected} " <<<"${LAST_STDOUT}"; then
    record PASS "identity: the announced comm is truncated to the kernel's 15 characters" "'${base}' (${#base} chars) announced as '${expected}'"
  else
    record FAIL "identity: the announced comm is truncated to the kernel's 15 characters" "expected 'comm ${expected}', stdout=${LAST_STDOUT}"
  fi
  if grep -qF "comm ${base} " <<<"${LAST_STDOUT}"; then
    record FAIL "identity: the announced comm is not the untruncated basename" "a comparison against '${base}' can never match /proc/<pid>/comm"
  else
    record PASS "identity: the announced comm is not the untruncated basename" "the full ${#base}-character name is not what the check would compare"
  fi
}

test_identity_conjunction_is_announced() {
  make_wsldesk_home "identity"
  run_launcher "identity" WAYLAND_DISPLAY=wayland-0

  local sock
  sock="$(announced_socket)"
  # The conjunction cannot use /proc/<pid>/exe here — kwin_wayland carries
  # cap_sys_nice, which makes it non-dumpable and makes exe read as the empty
  # string on a LIVE compositor. The announcement must therefore name the
  # replacement, and must never claim an exe check.
  if grep -qF "comm kwin_wayland + our own -s ${sock} + starttime" <<<"${LAST_STDOUT}"; then
    record PASS "identity: the announced conjunction is comm + our own -s + starttime" "the three parts a non-dumpable process still exposes"
  else
    record FAIL "identity: the announced conjunction is comm + our own -s + starttime" "stdout=${LAST_STDOUT}"
  fi
  if grep -qiE 'exe realpath|/proc/[^ ]*/exe' <<<"${LAST_STDOUT}"; then
    record FAIL "identity: never claims an exe-based check" "kwin_wayland carries cap_sys_nice=ep, so /proc/<pid>/exe is root-owned and reads EMPTY on a live compositor — an exe check reports DIED for a process that is running fine: ${LAST_STDOUT}"
  else
    record PASS "identity: never claims an exe-based check" "no exe comparison anywhere in the contract output"
  fi
}

test_missing_wsl_common() {
  make_wsldesk_home "lonely"
  local bindir="${SCRATCH_BASE}/lonely-bin"
  local home="${SCRATCH_BASE}/lonely-home"
  local rundir="${SCRATCH_BASE}/lonely-run"
  mkdir -p -- "${bindir}" "${home}" "${rundir}"
  cp -- "${LAUNCHER}" "${bindir}/kwin-wsl"
  chmod +x -- "${bindir}/kwin-wsl"

  local out rc
  out="$(env -i PATH="/usr/bin:/bin" HOME="${home}" USER="${USER:-tester}" XDG_RUNTIME_DIR="${rundir}" \
    WSLDESK_HOME="${FIXTURE_WSLDESK_HOME}" WSLDESK_DRY_RUN=1 WAYLAND_DISPLAY=wayland-0 \
    "${bindir}/kwin-wsl" 2>&1)"
  rc=$?

  if [[ "${rc}" -ne 0 ]] && grep -qF "wsl-common.sh is not next to this launcher" <<<"${out}"; then
    record PASS "no wsl-common.sh next to it: refuses, and says so plainly" "exit=${rc}"
  else
    record FAIL "no wsl-common.sh next to it: refuses, and says so plainly" "exit=${rc} output=${out}"
  fi

  # The positive control: the same copy works once the shared file is beside
  # it — i.e. the launcher resolves it relative to ITS OWN path.
  cp -- "${COMMON_SH}" "${bindir}/wsl-common.sh"
  out="$(env -i PATH="/usr/bin:/bin" HOME="${home}" USER="${USER:-tester}" XDG_RUNTIME_DIR="${rundir}" \
    WSLDESK_HOME="${FIXTURE_WSLDESK_HOME}" WSLDESK_DRY_RUN=1 WAYLAND_DISPLAY=wayland-0 \
    "${bindir}/kwin-wsl" 2>/dev/null)"
  rc=$?
  if [[ "${rc}" -eq 0 ]] && grep -q '^ACTION spawn ' <<<"${out}"; then
    record PASS "installed copy (launcher + wsl-common.sh) runs" "exit=${rc}, full dry run completed"
  else
    record FAIL "installed copy (launcher + wsl-common.sh) runs" "exit=${rc} output=${out}"
  fi
}

# ---------------------------------------------------------------------------
# 8. refuse_self_exec — the shared guard from wsl-common.sh, of which this
# launcher is the SECOND caller.
#
# Two ways to point this launcher at itself: name it as its own session
# command, or as its own compositor binary. The sway launcher's measured 2488
# recursive passes in 15 seconds is what this prevents, and it presents as a
# hang with nothing naming the cause.
#
# Both runs below are REAL (no WSLDESK_DRY_RUN) because the guard fires before
# the socket is picked and before any spawn — and both are wrapped in `timeout`
# so a regression fails this suite instead of eating the machine, with the
# refusal COUNTED: exactly one is the proof it refused rather than recursed.
# ---------------------------------------------------------------------------

install_launcher_as() {
  local bindir="$1" name="$2"
  mkdir -p -- "${bindir}"
  cp -- "${LAUNCHER}" "${bindir}/${name}"
  cp -- "${COMMON_SH}" "${bindir}/wsl-common.sh"
  chmod +x -- "${bindir}/${name}"
}

test_self_exec_as_session_command() {
  make_wsldesk_home "selfexec"
  local bindir="${SCRATCH_BASE}/selfexec-bin"
  local home="${SCRATCH_BASE}/selfexec-home"
  local rundir="${SCRATCH_BASE}/selfexec-run"
  mkdir -p -- "${home}" "${rundir}"
  install_launcher_as "${bindir}" "kwin-wsl"

  local out rc
  out="$(timeout 20 env -i PATH="${bindir}:/usr/bin:/bin" HOME="${home}" USER="${USER:-tester}" \
    XDG_RUNTIME_DIR="${rundir}" WAYLAND_DISPLAY=wayland-0 WSLDESK_HOME="${FIXTURE_WSLDESK_HOME}" \
    WSLDESK_TEST_KWIN="${SCRATCH_BASE}/no-such-kwin" \
    WSLDESK_KWIN_SESSION="kwin-wsl" \
    "${bindir}/kwin-wsl" 2>&1)"
  rc=$?

  if [[ "${rc}" -eq 124 ]]; then
    record FAIL "self-exec (session command): refuses instead of recursing" "TIMED OUT — it is running itself over and over"
    return
  fi
  if [[ "${rc}" -ne 0 ]]; then
    record PASS "self-exec (session command): refuses with a nonzero exit" "exit=${rc}"
  else
    record FAIL "self-exec (session command): refuses with a nonzero exit" "expected nonzero, got 0 — output=${out}"
  fi

  local refusals
  refusals="$(grep -cF "refusing to run" <<<"${out}")"
  if [[ "${refusals}" -eq 1 ]]; then
    record PASS "self-exec (session command): refused exactly once (no recursion)" "1 refusal in the whole transcript"
  else
    record FAIL "self-exec (session command): refused exactly once (no recursion)" "counted ${refusals} — output=${out}"
  fi
  if grep -q "as the session command" <<<"${out}"; then
    record PASS "self-exec (session command): the refusal names how it was about to be used" "message says 'as the session command'"
  else
    record FAIL "self-exec (session command): the refusal names how it was about to be used" "output=${out}"
  fi
  # The guard has to fire BEFORE anything is created.
  local leftovers
  leftovers="$(find "${rundir}" -mindepth 1 -maxdepth 1 -name 'wsl-kwin-*' -printf '%f ' 2>/dev/null || true)"
  if [[ -z "${leftovers}" ]]; then
    record PASS "self-exec (session command): refused before anything was created" "no socket in the scratch XDG_RUNTIME_DIR"
  else
    record FAIL "self-exec (session command): refused before anything was created" "found: ${leftovers}"
  fi
}

test_self_exec_as_compositor() {
  make_wsldesk_home "selfexec-c"
  local bindir="${SCRATCH_BASE}/selfexec-c-bin"
  local home="${SCRATCH_BASE}/selfexec-c-home"
  local rundir="${SCRATCH_BASE}/selfexec-c-run"
  mkdir -p -- "${home}" "${rundir}"
  install_launcher_as "${bindir}" "kwin-wsl"

  local out rc
  out="$(timeout 20 env -i PATH="${bindir}:/usr/bin:/bin" HOME="${home}" USER="${USER:-tester}" \
    XDG_RUNTIME_DIR="${rundir}" WAYLAND_DISPLAY=wayland-0 WSLDESK_HOME="${FIXTURE_WSLDESK_HOME}" \
    WSLDESK_TEST_KWIN="${bindir}/kwin-wsl" \
    "${bindir}/kwin-wsl" 2>&1)"
  rc=$?

  if [[ "${rc}" -ne 0 && "${rc}" -ne 124 ]] && grep -q "as the compositor binary" <<<"${out}"; then
    record PASS "self-exec (compositor binary): refuses" "exit=${rc}, message says 'as the compositor binary'"
  else
    record FAIL "self-exec (compositor binary): refuses" "exit=${rc} output=${out}"
  fi
}

test_self_exec_refuses_in_dry_run_too() {
  make_wsldesk_home "selfexec-dry"
  local bindir="${SCRATCH_BASE}/selfexec-dry-bin"
  local home="${SCRATCH_BASE}/selfexec-dry-home"
  local rundir="${SCRATCH_BASE}/selfexec-dry-run"
  mkdir -p -- "${home}" "${rundir}"
  install_launcher_as "${bindir}" "kwin-wsl"

  local out rc
  out="$(timeout 20 env -i PATH="${bindir}:/usr/bin:/bin" HOME="${home}" USER="${USER:-tester}" \
    XDG_RUNTIME_DIR="${rundir}" WSLDESK_DRY_RUN=1 WAYLAND_DISPLAY=wayland-0 \
    WSLDESK_HOME="${FIXTURE_WSLDESK_HOME}" WSLDESK_KWIN_SESSION="kwin-wsl" \
    "${bindir}/kwin-wsl" 2>&1)"
  rc=$?

  if [[ "${rc}" -ne 0 && "${rc}" -ne 124 ]]; then
    record PASS "self-exec (dry run): refused too" "exit=${rc} — a broken install is a precondition failure, not a simulated side effect"
  else
    record FAIL "self-exec (dry run): refused too" "exit=${rc} output=${out}"
  fi
  if grep -q '^ACTION ' <<<"${out}"; then
    record FAIL "self-exec (dry run): announces nothing it cannot do" "found ACTION lines: ${out}"
  else
    record PASS "self-exec (dry run): announces nothing it cannot do" "no ACTION line"
  fi
}

test_normal_session_command_is_not_refused() {
  # The positive control for section 8: a session command that resolves
  # somewhere other than this launcher must pass straight through. Without it,
  # a refuse_self_exec that refused EVERYTHING would still show green above.
  make_wsldesk_home "notself"
  run_launcher "notself" WAYLAND_DISPLAY=wayland-0 WSLDESK_KWIN_SESSION="/bin/sh -c true"

  if [[ "${LAST_EXIT}" -eq 0 ]] && grep -q '^ACTION run the session command' <<<"${LAST_STDOUT}"; then
    record PASS "self-exec guard: an ordinary session command runs untouched" "exit=0 and the session is announced"
  else
    record FAIL "self-exec guard: an ordinary session command runs untouched" "exit=${LAST_EXIT} stdout=${LAST_STDOUT} stderr=${LAST_STDERR}"
  fi
}

# ---------------------------------------------------------------------------

main() {
  test_refuse_without_wayland_display
  test_refuse_without_xdg_runtime_dir
  test_refuse_malformed_geometry
  test_refuse_nesting
  test_refuse_socket_name_taken
  test_free_socket_name_is_not_a_refusal

  test_normal_run

  test_config_dirs_prepends_not_replaces
  test_config_dirs_default_when_unset
  test_config_dirs_absent_when_kwinrc_not_installed
  test_xkb_option_exported_when_both_files_installed
  test_xkb_option_absent_when_nothing_installed
  test_xkb_option_absent_when_only_half_installed
  test_xkb_option_appends_and_never_replaces
  test_xkb_option_not_duplicated
  test_xkb_option_absent_when_rules_file_has_no_mapping
  test_warns_when_kxkbrc_missing_from_an_installed_pack
  test_never_touches_the_users_own_kwinrc

  test_geometry_override
  test_geometry_from_wsldesk_mode

  test_session_from_env
  test_session_from_argv
  test_no_session
  test_session_is_never_handed_to_kwin

  test_dbus_reuses_an_existing_bus
  test_dbus_starts_a_private_bus_when_there_is_none

  test_kwin_test_hook
  test_announced_comm_is_truncated_like_the_kernel_does
  test_identity_conjunction_is_announced
  test_missing_wsl_common

  test_self_exec_as_session_command
  test_self_exec_as_compositor
  test_self_exec_refuses_in_dry_run_too
  test_normal_session_command_is_not_refused

  # The real runtime directory, unchanged. It holds this machine's LIVE
  # desktop socket; a suite that disturbed it would be a worse bug than
  # anything it tests.
  local real_after
  real_after="$(find "${REAL_RUNTIME_DIR}" -mindepth 1 -maxdepth 1 -name 'wayland-*' -o -mindepth 1 -maxdepth 1 -name 'wsl-kwin-*' 2>/dev/null | sort || true)"
  if [[ "${real_after}" == "${REAL_RUNTIME_BEFORE}" ]]; then
    record PASS "real ${REAL_RUNTIME_DIR} untouched (no socket created or removed)" "identical listing before/after the whole suite"
  else
    record FAIL "real ${REAL_RUNTIME_DIR} untouched (no socket created or removed)" "before: ${REAL_RUNTIME_BEFORE} after: ${real_after}"
  fi

  local kwinrc_after="absent"
  [[ -e "${REAL_KWINRC}" ]] && kwinrc_after="present:$(stat -c '%i:%Y' -- "${REAL_KWINRC}" 2>/dev/null || echo unknown)"
  if [[ "${kwinrc_after}" == "${REAL_KWINRC_BEFORE}" ]]; then
    record PASS "real ${REAL_KWINRC} untouched" "${kwinrc_after} — same as before the suite"
  else
    record FAIL "real ${REAL_KWINRC} untouched" "before: ${REAL_KWINRC_BEFORE} after: ${kwinrc_after}"
  fi

  print_summary
  exit "${OVERALL_RC}"
}

main "$@"
